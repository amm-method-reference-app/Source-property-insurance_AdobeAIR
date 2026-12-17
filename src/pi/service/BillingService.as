package pi.service {
    import pi.core.AppError;
    import pi.core.Audit;
    import pi.core.Config;
    import pi.core.Const;
    import pi.core.DateUtil;
    import pi.core.Log;
    import pi.core.Money;
    import pi.core.Ref;
    import pi.core.Validate;
    import pi.db.Database;
    import pi.security.Context;
    import pi.security.Permission;

    /**
     * Invoices, payments, refunds and commissions. Every method is static (services are stateless).
     *
     * Money rules
     *  - invoice.paid_cents is the NET paid amount: posted payments minus posted refunds. A refund that is still
     *    PendingApproval has not moved any money. balance() therefore just sums invoice rows.
     *  - Void invoices are ignored by balance and aging. A void invoice keeps its original amount_cents because the
     *    schema forbids a zero amount.
     *  - An invoice stays Overdue (even after a part payment) until it is paid in full; see nextStatus().
     *
     * Aging buckets are measured in whole days past due_date: 1..30 -> "0-30", 31..60, 61..90, and "90+" means more than 90.
     *
     * Known limitations (sample design): endorsements do not change an already accrued commission, and a Paid
     * commission is not clawed back when the policy is cancelled (reverseCommission only turns Earned rows into Reversed).
     */
    public class BillingService {
        private static const INVOICE_STATUSES:Array = [Const.INV_OPEN, Const.INV_PARTIAL, Const.INV_PAID, Const.INV_OVERDUE, Const.INV_VOID];

        private static const INVOICE_SELECT:String =
            "SELECT i.*, CASE WHEN i.status = 'Void' THEN 0 ELSE i.amount_cents - i.paid_cents END AS outstanding_cents, " +
            "p.policy_no AS policy_no, " +
            "COALESCE(c.org_name, TRIM(COALESCE(c.first_name, '') || ' ' || COALESCE(c.last_name, ''))) AS customer_name " +
            "FROM invoice i JOIN policy p ON p.id = i.policy_id JOIN customer c ON c.id = i.customer_id";

        // ---------------------------------------------------------------- reads

        public static function searchInvoices(ctx:Context, text:String, status:String, policyId:Number = 0, limit:int = 0):Array {
            ctx.require(Permission.BILLING_READ);
            var where:Array = [];
            var params:Object = {};
            var term:String = Validate.trim(text);
            if (term.length > 0) {
                // one parameter name per column keeps each named parameter used exactly once
                var columns:Array = ["i.invoice_no", "p.policy_no", "c.org_name",
                    "(COALESCE(c.first_name, '') || ' ' || COALESCE(c.last_name, ''))"];
                var likes:Array = [];
                for (var k:int = 0; k < columns.length; k++) {
                    likes.push(String(columns[k]) + " LIKE :t" + k + " ESCAPE '\\'");
                    params["t" + k] = "%" + Database.likeEscape(term) + "%";
                }
                where.push("(" + likes.join(" OR ") + ")");
            }
            if (status != null && status != "") {
                Validate.oneOf(status, INVOICE_STATUSES, "Status");
                where.push("i.status = :status");
                params.status = status;
            }
            if (policyId > 0) {
                where.push("i.policy_id = :pid");
                params.pid = policyId;
            }
            var sql:String = INVOICE_SELECT + (where.length > 0 ? " WHERE " + where.join(" AND ") : "") +
                " ORDER BY i.id DESC LIMIT " + Config.boundedLimit(ctx.db, limit);
            return ctx.db.query(sql, params);
        }

        public static function getInvoice(ctx:Context, id:Number):Object {
            ctx.require(Permission.BILLING_READ);
            var row:Object = ctx.db.one(INVOICE_SELECT + " WHERE i.id = :id", {id: id});
            if (row == null) {
                throw AppError.notFound("Invoice");
            }
            return row;
        }

        public static function payments(ctx:Context, invoiceId:Number):Array {
            ctx.require(Permission.BILLING_READ);
            return ctx.db.query("SELECT * FROM payment WHERE invoice_id = :id ORDER BY id", {id: invoiceId});
        }

        /** billed = non-void invoice amounts; paid = net of refunds; outstanding = billed - paid. */
        public static function balance(ctx:Context, policyId:Number):Object {
            ctx.require(Permission.BILLING_READ);
            loadPolicy(ctx.db, policyId);
            var row:Object = ctx.db.one("SELECT COALESCE(SUM(amount_cents), 0) AS billed, COALESCE(SUM(paid_cents), 0) AS paid " +
                "FROM invoice WHERE policy_id = :pid AND status <> 'Void'", {pid: policyId});
            var billed:Number = Number(row.billed);
            var paid:Number = Number(row.paid);
            return {billedCents: billed, paidCents: paid, outstandingCents: billed - paid};
        }

        public static function commissions(ctx:Context, policyId:Number = 0, agentCode:String = ""):Array {
            ctx.require(Permission.BILLING_READ);
            var where:Array = [];
            var params:Object = {};
            if (policyId > 0) {
                where.push("c.policy_id = :pid");
                params.pid = policyId;
            }
            if (agentCode != null && agentCode != "") {
                where.push("c.agent_code = :agent");
                params.agent = agentCode;
            }
            return ctx.db.query("SELECT c.*, p.policy_no AS policy_no FROM commission c JOIN policy p ON p.id = c.policy_id" +
                (where.length > 0 ? " WHERE " + where.join(" AND ") : "") +
                " ORDER BY c.id DESC LIMIT " + Config.boundedLimit(ctx.db, 0), params);
        }

        /** Outstanding amounts of invoices past due, in the four buckets described in the class header. */
        public static function agingReport(ctx:Context):Array {
            ctx.require(Permission.BILLING_READ);
            var today:String = DateUtil.today();
            var buckets:Array = [
                {bucket: "0-30", count: 0, outstandingCents: 0},
                {bucket: "31-60", count: 0, outstandingCents: 0},
                {bucket: "61-90", count: 0, outstandingCents: 0},
                {bucket: "90+", count: 0, outstandingCents: 0}
            ];
            var rows:Array = ctx.db.query("SELECT due_date, amount_cents, paid_cents FROM invoice " +
                "WHERE status IN ('Open', 'Partial', 'Overdue') AND due_date < :today", {today: today});
            for (var i:int = 0; i < rows.length; i++) {
                var owed:Number = Number(rows[i].amount_cents) - Number(rows[i].paid_cents);
                if (owed <= 0) {
                    continue;
                }
                var days:int = DateUtil.daysBetween(String(rows[i].due_date), today);
                var slot:int = days <= 30 ? 0 : (days <= 60 ? 1 : (days <= 90 ? 2 : 3));
                var bucket:Object = buckets[slot];
                bucket.count = int(bucket.count) + 1;
                bucket.outstandingCents = Number(bucket.outstandingCents) + owed;
            }
            return buckets;
        }

        // ---------------------------------------------------------------- payments and refunds

        public static function recordPayment(ctx:Context, invoiceId:Number, amountCents:Number, method:String,
                                             reference:String, receivedDate:String):Number {
            ctx.require(Permission.BILLING_WRITE);
            Validate.id(invoiceId, "Invoice");
            Validate.positiveCents(amountCents, "Payment amount");
            Validate.oneOf(method, Const.METHODS, "Payment method");
            var refText:String = cleanText(reference, 60, "Reference");
            Validate.date(receivedDate, "Received date");
            if (receivedDate > DateUtil.today()) {
                throw AppError.validation("The received date cannot be in the future.");
            }
            return ctx.db.tx(function():Number {
                var inv:Object = loadInvoice(ctx.db, invoiceId);
                if (String(inv.status) == Const.INV_VOID) {
                    throw AppError.state("A void invoice cannot take payments.");
                }
                var amount:Number = Number(inv.amount_cents);
                var paid:Number = Number(inv.paid_cents);
                var outstanding:Number = amount - paid;
                if (outstanding <= 0) {
                    throw AppError.state("This invoice is already paid in full.");
                }
                if (amountCents > outstanding) {
                    throw AppError.validation("The payment of " + Money.fmt(amountCents) + " is more than the outstanding balance of " +
                        Money.fmt(outstanding) + ".");
                }
                var id:Number = ctx.db.insert("INSERT INTO payment (invoice_id, kind, amount_cents, method, reference, received_date, status, requested_by, created_at) " +
                    "VALUES (:inv, 'Payment', :amt, :method, :ref, :rd, 'Posted', :by, :ts)",
                    {inv: invoiceId, amt: amountCents, method: method, ref: refText.length == 0 ? null : refText,
                        rd: receivedDate, by: ctx.username, ts: DateUtil.stamp()});
                writeInvoice(ctx.db, Number(inv.id), amount, paid + amountCents,
                    nextStatus(String(inv.status), String(inv.due_date), amount, paid + amountCents, DateUtil.today()));
                ctx.audit("payment", id, "payment.record", Audit.OK, "invoice " + inv.invoice_no + " amount " + Money.plain(amountCents));
                return id;
            });
        }

        /**
         * A refund below REFUND_APPROVAL_CENTS is posted and applied at once. At or above it, the row waits as
         * PendingApproval and the invoice is untouched until a different user approves it.
         */
        public static function requestRefund(ctx:Context, invoiceId:Number, amountCents:Number, method:String, reason:String):Number {
            ctx.require(Permission.BILLING_WRITE);
            Validate.id(invoiceId, "Invoice");
            Validate.positiveCents(amountCents, "Refund amount");
            Validate.oneOf(method, Const.METHODS, "Refund method");
            var why:String = Validate.required(reason, "Reason");
            Validate.maxLen(why, 200, "Reason");
            Validate.noControl(why, "Reason");
            return ctx.db.tx(function():Number {
                var inv:Object = loadInvoice(ctx.db, invoiceId);
                if (String(inv.status) == Const.INV_VOID) {
                    throw AppError.state("A void invoice cannot be refunded.");
                }
                var paid:Number = Number(inv.paid_cents);
                var waiting:Number = Number(ctx.db.scalar("SELECT COALESCE(SUM(amount_cents), 0) FROM payment " +
                    "WHERE invoice_id = :id AND kind = 'Refund' AND status = 'PendingApproval'", {id: invoiceId}));
                if (amountCents > paid - waiting) {
                    throw AppError.validation("The refund of " + Money.fmt(amountCents) + " is more than the " +
                        Money.fmt(paid - waiting) + " that can still be refunded on this invoice.");
                }
                var needsApproval:Boolean = amountCents >= Config.getNumber(ctx.db, Config.REFUND_APPROVAL_CENTS);
                var id:Number = ctx.db.insert("INSERT INTO payment (invoice_id, kind, amount_cents, method, reference, received_date, status, requested_by, created_at) " +
                    "VALUES (:inv, 'Refund', :amt, :method, :ref, :rd, :status, :by, :ts)",
                    {inv: invoiceId, amt: amountCents, method: method, ref: why, rd: DateUtil.today(),
                        status: needsApproval ? Const.PMT_PENDING : Const.PMT_POSTED, by: ctx.username, ts: DateUtil.stamp()});
                if (!needsApproval) {
                    applyRefund(ctx.db, inv, amountCents);
                }
                ctx.audit("payment", id, needsApproval ? "refund.request" : "refund.post", Audit.OK,
                    "invoice " + inv.invoice_no + " amount " + Money.plain(amountCents));
                return id;
            });
        }

        public static function approveRefund(ctx:Context, paymentId:Number):void {
            ctx.require(Permission.REFUND_APPROVE);
            var pay:Object = pendingRefund(ctx, paymentId, "refund.approve");
            ctx.db.tx(function():void {
                var inv:Object = loadInvoice(ctx.db, Number(pay.invoice_id));
                if (Number(pay.amount_cents) > Number(inv.paid_cents)) {
                    throw AppError.state("The invoice no longer has enough paid balance for this refund.");
                }
                ctx.db.exec("UPDATE payment SET status = 'Posted', approved_by = :by WHERE id = :id AND status = 'PendingApproval'",
                    {by: ctx.username, id: paymentId});
                applyRefund(ctx.db, inv, Number(pay.amount_cents));
                ctx.audit("payment", paymentId, "refund.approve", Audit.OK, "amount " + Money.plain(Number(pay.amount_cents)));
            });
        }

        public static function rejectRefund(ctx:Context, paymentId:Number, reason:String):void {
            ctx.require(Permission.REFUND_APPROVE);
            var why:String = Validate.required(reason, "Reason");
            Validate.maxLen(why, 200, "Reason");
            Validate.noControl(why, "Reason");
            pendingRefund(ctx, paymentId, "refund.reject");
            ctx.db.tx(function():void {
                ctx.db.exec("UPDATE payment SET status = 'Rejected', approved_by = :by WHERE id = :id AND status = 'PendingApproval'",
                    {by: ctx.username, id: paymentId});
                ctx.audit("payment", paymentId, "refund.reject", Audit.OK, why);
            });
        }

        public static function voidInvoice(ctx:Context, invoiceId:Number, reason:String):void {
            ctx.require(Permission.BILLING_WRITE);
            var why:String = Validate.required(reason, "Reason");
            Validate.maxLen(why, 200, "Reason");
            Validate.noControl(why, "Reason");
            ctx.db.tx(function():void {
                var inv:Object = loadInvoice(ctx.db, invoiceId);
                if (String(inv.status) == Const.INV_VOID) {
                    throw AppError.state("The invoice is already void.");
                }
                if (Number(inv.paid_cents) != 0) {
                    throw AppError.state("An invoice with payments cannot be voided. Refund the payments first.");
                }
                ctx.db.exec("UPDATE invoice SET status = 'Void' WHERE id = :id", {id: invoiceId});
                ctx.audit("invoice", invoiceId, "invoice.void", Audit.OK, why);
            });
        }

        public static function payCommission(ctx:Context, id:Number):void {
            ctx.require(Permission.BILLING_WRITE);
            var row:Object = ctx.db.one("SELECT id, status, amount_cents FROM commission WHERE id = :id", {id: id});
            if (row == null) {
                throw AppError.notFound("Commission");
            }
            if (String(row.status) != Const.COM_EARNED) {
                throw AppError.state("Only an earned commission can be paid.");
            }
            ctx.db.tx(function():void {
                ctx.db.exec("UPDATE commission SET status = 'Paid' WHERE id = :id AND status = 'Earned'", {id: id});
                ctx.audit("commission", id, "commission.pay", Audit.OK, "amount " + Money.plain(Number(row.amount_cents)));
            });
        }

        // ---------------------------------------------------------------- HOOKs (callers have checked their own permission)

        /** HOOK. Splits the policy premium over n monthly invoices; the last one absorbs the remainder. Returns the invoice ids. */
        public static function createInstallments(ctx:Context, policyId:Number, installments:int):Array {
            var maxCount:int = Config.getInt(ctx.db, Config.MAX_INSTALLMENTS);
            if (installments < 1 || installments > maxCount) {
                throw AppError.validation("The number of installments must be from 1 to " + maxCount + ".");
            }
            var pol:Object = loadPolicy(ctx.db, policyId);
            var premium:Number = Number(pol.premium_cents);
            if (premium < installments) {
                throw AppError.validation("The premium is too small to divide into " + installments + " installments.");
            }
            return ctx.db.tx(function():Array {
                if (Number(ctx.db.scalar("SELECT COUNT(*) FROM invoice WHERE policy_id = :pid", {pid: policyId})) > 0) {
                    throw new AppError("This policy already has invoices.", AppError.CONFLICT);
                }
                var parts:Array = Money.split(premium, installments);
                var ids:Array = [];
                for (var n:int = 0; n < installments; n++) {
                    // months are added to the effective date each time (not chained) so a 31st does not drift to the 28th
                    ids.push(insertInvoice(ctx.db, pol, n + 1, installments,
                        DateUtil.addMonths(String(pol.effective_date), n), Number(parts[n])));
                }
                ctx.audit("policy", policyId, "billing.installments", Audit.OK,
                    installments + " invoices for " + Money.plain(premium));
                return ids;
            });
        }

        /**
         * HOOK. Positive delta: one new invoice due today. Negative delta: the unpaid part of the invoices is reduced
         * starting from the latest one (an invoice that reaches its paid amount becomes Paid; one with nothing paid
         * that is wiped out becomes Void). Only when every invoice is already fully paid is money given back: the
         * paid invoices are reduced latest first and ONE Posted Refund row with reference "return premium" is written
         * against the latest invoice that gave money back.
         */
        public static function applyPremiumChange(ctx:Context, policyId:Number, deltaCents:Number):void {
            if (!Money.isCents(deltaCents)) {
                throw AppError.validation("The premium change must be a whole number of cents.");
            }
            var pol:Object = loadPolicy(ctx.db, policyId);
            if (deltaCents == 0) {
                return;
            }
            ctx.db.tx(function():void {
                if (deltaCents > 0) {
                    insertInvoice(ctx.db, pol, 1, 1, DateUtil.today(), deltaCents);
                    ctx.audit("policy", policyId, "billing.premium_up", Audit.OK, "amount " + Money.plain(deltaCents));
                    return;
                }
                reduceInvoices(ctx, pol, -deltaCents);
            });
        }

        /** HOOK. One Earned row per policy; a policy whose commission was Reversed (cancel) accrues a new one on reinstatement. */
        public static function accrueCommission(ctx:Context, policyId:Number):void {
            var pol:Object = loadPolicy(ctx.db, policyId);
            var agent:String = pol.agent_code == null ? "" : Validate.trim(String(pol.agent_code));
            if (agent.length == 0) {
                return;
            }
            ctx.db.tx(function():void {
                if (Number(ctx.db.scalar("SELECT COUNT(*) FROM commission WHERE policy_id = :pid AND status <> 'Reversed'", {pid: policyId})) > 0) {
                    return;
                }
                var rate:int = Config.getInt(ctx.db, Config.COMMISSION_RATE_BP);
                if (rate < 0 || rate > 10000) {
                    throw AppError.validation("The commission rate setting must be between 0 and 10000 basis points.");
                }
                var amount:Number = Money.mulBp(Number(pol.premium_cents), rate);
                var id:Number = ctx.db.insert("INSERT INTO commission (policy_id, agent_code, rate_bp, amount_cents, status, created_at) " +
                    "VALUES (:pid, :agent, :rate, :amt, 'Earned', :ts)",
                    {pid: policyId, agent: agent, rate: rate, amt: amount, ts: DateUtil.stamp()});
                ctx.audit("commission", id, "commission.accrue", Audit.OK, "policy " + policyId + " amount " + Money.plain(amount));
            });
        }

        public static function reverseCommission(ctx:Context, policyId:Number):void {
            ctx.db.tx(function():void {
                var changed:int = ctx.db.exec("UPDATE commission SET status = 'Reversed' WHERE policy_id = :pid AND status = 'Earned'", {pid: policyId});
                if (changed > 0) {
                    ctx.audit("policy", policyId, "commission.reverse", Audit.OK, changed + " rows");
                }
            });
        }

        /**
         * HOOK. Open/Partial invoices whose due date has passed become Overdue and get one Notification task each.
         * Each invoice has its own transaction so one bad row does not block the others. Returns how many were marked.
         */
        public static function markOverdue(ctx:Context):int {
            var rows:Array = ctx.db.query("SELECT id FROM invoice WHERE status IN ('Open', 'Partial') AND due_date < :today ORDER BY id",
                {today: DateUtil.today()});
            var marked:int = 0;
            for (var i:int = 0; i < rows.length; i++) {
                try {
                    markOneOverdue(ctx, Number(rows[i].id));
                    marked++;
                } catch (e:Error) {
                    if (ctx.db.inTransaction) {
                        // inside a caller's transaction a swallowed failure could commit half an invoice update
                        throw e;
                    }
                    Log.error(ctx.db, "BillingService.markOverdue", "Invoice " + rows[i].id + " could not be marked overdue: " + e.message);
                }
            }
            return marked;
        }

        // ---------------------------------------------------------------- helpers

        private static function markOneOverdue(ctx:Context, invoiceId:Number):void {
            ctx.db.tx(function():void {
                var inv:Object = loadInvoice(ctx.db, invoiceId);
                ctx.db.exec("UPDATE invoice SET status = 'Overdue' WHERE id = :id", {id: invoiceId});
                TaskService.addSystem(ctx.db, Const.TASK_NOTIFICATION, "Invoice " + inv.invoice_no + " is overdue",
                    "Due " + inv.due_date + ", outstanding " + Money.fmt(Number(inv.amount_cents) - Number(inv.paid_cents)) + ".",
                    DateUtil.today(), null, "Invoice", invoiceId);
                ctx.audit("invoice", invoiceId, "invoice.overdue", Audit.OK, "due " + inv.due_date);
            });
        }

        /** Shared by the negative branch of applyPremiumChange; runs inside its transaction. */
        private static function reduceInvoices(ctx:Context, pol:Object, reduction:Number):void {
            var db:Database = ctx.db;
            var today:String = DateUtil.today();
            var remaining:Number = reduction;
            var latestFirst:String = "SELECT * FROM invoice WHERE policy_id = :pid AND status <> 'Void' ORDER BY due_date DESC, id DESC";
            var rows:Array = db.query(latestFirst, {pid: pol.id});
            var i:int;
            var inv:Object;
            var amount:Number;
            var paid:Number;
            var take:Number;
            for (i = 0; i < rows.length && remaining > 0; i++) {
                inv = rows[i];
                amount = Number(inv.amount_cents);
                paid = Number(inv.paid_cents);
                take = Math.min(amount - paid, remaining);
                if (take <= 0) {
                    continue;
                }
                remaining -= take;
                if (take == amount) {
                    db.exec("UPDATE invoice SET status = 'Void' WHERE id = :id", {id: inv.id});
                } else {
                    reshape(db, inv, amount - take, paid, today);
                }
            }
            var refunded:Number = 0;
            var refundInvoice:Number = 0;
            if (remaining > 0) {
                rows = db.query(latestFirst, {pid: pol.id});
                for (i = 0; i < rows.length && remaining > 0; i++) {
                    inv = rows[i];
                    amount = Number(inv.amount_cents);
                    paid = Number(inv.paid_cents);
                    take = Math.min(paid, remaining);
                    if (take <= 0) {
                        continue;
                    }
                    remaining -= take;
                    refunded += take;
                    if (refundInvoice == 0) {
                        refundInvoice = Number(inv.id);
                    }
                    if (take == amount) {
                        db.exec("UPDATE invoice SET status = 'Void', paid_cents = 0 WHERE id = :id", {id: inv.id});
                    } else {
                        reshape(db, inv, amount - take, paid - take, today);
                    }
                }
            }
            if (refunded > 0) {
                db.insert("INSERT INTO payment (invoice_id, kind, amount_cents, method, reference, received_date, status, requested_by, created_at) " +
                    "VALUES (:inv, 'Refund', :amt, 'Check', 'return premium', :rd, 'Posted', :by, :ts)",
                    {inv: refundInvoice, amt: refunded, rd: today, by: ctx.username, ts: DateUtil.stamp()});
            }
            if (remaining > 0) {
                // the reduction exceeded everything billed; nothing more can be taken back, so say so rather than hide it
                Log.warn(db, "BillingService.applyPremiumChange", "Premium reduction on policy " + pol.id + " exceeded the billed amount by " + Money.plain(remaining));
            }
            ctx.audit("policy", pol.id, "billing.premium_down", Audit.OK,
                "reduction " + Money.plain(reduction) + ", refunded " + Money.plain(refunded));
        }

        private static function reshape(db:Database, inv:Object, newAmount:Number, newPaid:Number, today:String):void {
            writeInvoice(db, Number(inv.id), newAmount, newPaid,
                nextStatus(String(inv.status), String(inv.due_date), newAmount, newPaid, today));
        }

        private static function applyRefund(db:Database, inv:Object, amount:Number):void {
            var amountNow:Number = Number(inv.amount_cents);
            var newPaid:Number = Number(inv.paid_cents) - amount;
            writeInvoice(db, Number(inv.id), amountNow, newPaid,
                nextStatus(String(inv.status), String(inv.due_date), amountNow, newPaid, DateUtil.today()));
        }

        private static function writeInvoice(db:Database, id:Number, amount:Number, paid:Number, status:String):void {
            db.exec("UPDATE invoice SET amount_cents = :amt, paid_cents = :paid, status = :status WHERE id = :id",
                {amt: amount, paid: paid, status: status, id: id});
        }

        /**
         * Paid when covered. Overdue is sticky until then (a part payment does not make a late invoice current again),
         * and a Paid invoice that is reopened by a refund after its due date goes back to Overdue.
         */
        private static function nextStatus(current:String, dueDate:String, amount:Number, paid:Number, today:String):String {
            if (paid >= amount) {
                return Const.INV_PAID;
            }
            if (current == Const.INV_OVERDUE || (current == Const.INV_PAID && dueDate < today)) {
                return Const.INV_OVERDUE;
            }
            return paid > 0 ? Const.INV_PARTIAL : Const.INV_OPEN;
        }

        private static function insertInvoice(db:Database, pol:Object, no:int, total:int, dueDate:String, amount:Number):Number {
            return db.insert("INSERT INTO invoice (invoice_no, policy_id, customer_id, installment_no, installments_total, due_date, amount_cents, paid_cents, status, created_at) " +
                "VALUES (:no, :pid, :cid, :n, :total, :due, :amt, 0, 'Open', :ts)",
                {no: Ref.next(db, Ref.INVOICE), pid: pol.id, cid: pol.customer_id, n: no, total: total,
                    due: dueDate, amt: amount, ts: DateUtil.stamp()});
        }

        /** Loads a refund still waiting for a decision and enforces the four-eyes rule (decider differs from requester). */
        private static function pendingRefund(ctx:Context, paymentId:Number, action:String):Object {
            var pay:Object = ctx.db.one("SELECT * FROM payment WHERE id = :id", {id: paymentId});
            if (pay == null || String(pay.kind) != Const.KIND_REFUND) {
                throw AppError.notFound("Refund");
            }
            if (String(pay.status) != Const.PMT_PENDING) {
                throw AppError.state("Only a refund that is waiting for approval can be decided.");
            }
            if (pay.requested_by != null && String(pay.requested_by) == ctx.username) {
                ctx.audit("payment", paymentId, action, Audit.DENIED, "requester cannot decide own refund");
                throw new AppError("A refund must be decided by someone other than the person who requested it.", AppError.DENIED);
            }
            return pay;
        }

        private static function loadInvoice(db:Database, id:Number):Object {
            var row:Object = db.one("SELECT * FROM invoice WHERE id = :id", {id: id});
            if (row == null) {
                throw AppError.notFound("Invoice");
            }
            return row;
        }

        private static function loadPolicy(db:Database, policyId:Number):Object {
            var row:Object = db.one("SELECT id, customer_id, effective_date, premium_cents, agent_code FROM policy WHERE id = :id", {id: policyId});
            if (row == null) {
                throw AppError.notFound("Policy");
            }
            return row;
        }

        /** Optional single-line text: trimmed, length-limited, no control characters. Returns "" when empty. */
        private static function cleanText(value:String, max:int, label:String):String {
            var s:String = Validate.trim(value);
            Validate.maxLen(s, max, label);
            Validate.noControl(s, label);
            return s;
        }
    }
}
