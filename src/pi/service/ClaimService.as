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
     * Claims: first notice of loss, status workflow, reserves, payments and recoveries. All methods are static.
     *
     * Money model. claim.reserve_cents is the sum of the two reserve rows and is the TOTAL expected cost of each type,
     * paid amounts included; the still-outstanding part is reserve - paid. Invariants kept by every writer here:
     *   - for each type, Issued + Pending + Approved payments never exceed the reserve row (setReserve and requestPayment),
     *   - for each type, Issued payments never exceed the reserve row (issuePayment),
     *   - claim.recovery_cents never exceeds claim.paid_cents (recordRecovery).
     * Closing or denying a claim releases the reserve (rows and total go to 0) while paid_cents stays, so the first
     * invariant applies to claims that are not Closed or Denied. After a reopen, setReserve refuses any reserve below
     * what was already paid for that type, which restores the invariant.
     *
     * Status workflow (single table in moves()):
     *   Open and Reopened -> Under Review, Denied, Closed;  Under Review -> Approved, Denied, Closed;
     *   Approved -> Closed;  Denied and Closed -> Reopened.
     *
     * Error codes: a cap on money is LIMIT, a wrong status is STATE, bad input is VALIDATION, and the four-eyes rule
     * (approver equals requester) is DENIED. claim.updated_at means "last handled by a person"; every write below that a
     * person does moves it (through addActivity), which is what the stale-reserve job reads.
     */
    public class ClaimService {
        private static const RESERVE_TYPES:Array = [Const.RES_INDEMNITY, Const.RES_EXPENSE];
        private static const PAYMENT_TYPES:Array = [Const.PAY_INDEMNITY, Const.PAY_EXPENSE];
        private static const SELECT_CLAIM:String = "SELECT c.*, p.policy_no AS policy_no, p.tiv_cents AS tiv_cents, " +
            "COALESCE(NULLIF(cu.org_name, ''), TRIM(COALESCE(cu.first_name, '') || ' ' || COALESCE(cu.last_name, ''))) AS customer_name " +
            "FROM claim c JOIN policy p ON p.id = c.policy_id JOIN customer cu ON cu.id = p.customer_id ";

        private static var _moves:Object = null;

        private static function moves():Object {
            if (_moves == null) {
                var table:Object = {};
                table[Const.CLM_OPEN] = [Const.CLM_REVIEW, Const.CLM_DENIED, Const.CLM_CLOSED];
                table[Const.CLM_REOPENED] = [Const.CLM_REVIEW, Const.CLM_DENIED, Const.CLM_CLOSED];
                table[Const.CLM_REVIEW] = [Const.CLM_APPROVED, Const.CLM_DENIED, Const.CLM_CLOSED];
                table[Const.CLM_APPROVED] = [Const.CLM_CLOSED];
                table[Const.CLM_DENIED] = [Const.CLM_REOPENED];
                table[Const.CLM_CLOSED] = [Const.CLM_REOPENED];
                _moves = table;
            }
            return _moves;
        }

        public static function canTransition(fromStatus:String, toStatus:String):Boolean {
            var allowed:Array = moves()[fromStatus] as Array;
            return allowed != null && allowed.indexOf(toStatus) >= 0;
        }

        // ---------------------------------------------------------------- reads

        public static function search(ctx:Context, text:String, status:String, assignedTo:String, policyId:Number = 0, limit:int = 0):Array {
            ctx.require(Permission.CLAIM_READ);
            var sql:String = SELECT_CLAIM + "WHERE 1 = 1";
            var params:Object = {};
            var needle:String = Validate.trim(text);
            if (needle.length > 0) {
                sql += " AND (c.claim_no LIKE :t ESCAPE '\\' OR c.description LIKE :t ESCAPE '\\' OR p.policy_no LIKE :t ESCAPE '\\' " +
                    "OR cu.first_name LIKE :t ESCAPE '\\' OR cu.last_name LIKE :t ESCAPE '\\' OR cu.org_name LIKE :t ESCAPE '\\')";
                params.t = "%" + Database.likeEscape(needle) + "%";
            }
            var wantedStatus:String = Validate.trim(status);
            if (wantedStatus.length > 0) {
                sql += " AND c.status = :st";
                params.st = wantedStatus;
            }
            var wantedUser:String = Validate.trim(assignedTo);
            if (wantedUser.length > 0) {
                sql += " AND c.assigned_to = :asg";
                params.asg = wantedUser;
            }
            if (policyId > 0) {
                sql += " AND c.policy_id = :pid";
                params.pid = policyId;
            }
            sql += " ORDER BY c.id DESC LIMIT " + Config.boundedLimit(ctx.db, limit);
            return ctx.db.query(sql, params);
        }

        public static function get(ctx:Context, id:Number):Object {
            ctx.require(Permission.CLAIM_READ);
            return loadClaim(ctx.db, id);
        }

        public static function activity(ctx:Context, id:Number):Array {
            ctx.require(Permission.CLAIM_READ);
            loadClaim(ctx.db, id);
            return ctx.db.query("SELECT * FROM claim_activity WHERE claim_id = :c ORDER BY id DESC", {c: id});
        }

        public static function reserves(ctx:Context, id:Number):Array {
            ctx.require(Permission.CLAIM_READ);
            loadClaim(ctx.db, id);
            return ctx.db.query("SELECT * FROM reserve WHERE claim_id = :c ORDER BY reserve_type", {c: id});
        }

        public static function payments(ctx:Context, id:Number):Array {
            ctx.require(Permission.CLAIM_READ);
            loadClaim(ctx.db, id);
            return ctx.db.query("SELECT * FROM claim_payment WHERE claim_id = :c ORDER BY id", {c: id});
        }

        /** Paid plus the outstanding part of the reserve, less recoveries, never below 0. */
        public static function netIncurred(ctx:Context, claimId:Number):Number {
            ctx.require(Permission.CLAIM_READ);
            var claim:Object = loadClaim(ctx.db, claimId);
            var paid:Number = Number(claim.paid_cents);
            var outstanding:Number = Math.max(Number(claim.reserve_cents) - paid, 0);
            return Math.max(paid + outstanding - Number(claim.recovery_cents), 0);
        }

        // ---------------------------------------------------------------- intake and handling

        public static function fnol(ctx:Context, f:Object):Number {
            ctx.require(Permission.CLAIM_WRITE);
            var db:Database = ctx.db;
            var policyId:Number = Validate.id(f.policyId, "Policy");
            var lossDate:String = Validate.date(String(f.lossDate), "Loss date");
            var lossType:String = Validate.oneOf(String(f.lossType), Const.LOSS_TYPES, "Loss type");
            var description:String = Validate.required(f.description, "Description");
            Validate.maxLen(description, 2000, "Description");
            var today:String = DateUtil.today();
            if (lossDate > today) {
                throw AppError.validation("The loss date cannot be in the future.");
            }
            var newId:Number = 0;
            db.tx(function():void {
                var policy:Object = db.one("SELECT * FROM policy WHERE id = :id", {id: policyId});
                if (policy == null) {
                    throw AppError.notFound("Policy");
                }
                checkCovered(policy, lossDate);
                var claimNo:String = Ref.next(db, Ref.CLAIM);
                var stamp:String = DateUtil.stamp();
                newId = db.insert("INSERT INTO claim (claim_no, policy_id, loss_date, reported_date, loss_type, description, status, " +
                    "created_at, updated_at) VALUES (:no, :pid, :ld, :rd, :lt, :d, :s, :t, :t)",
                    {no: claimNo, pid: policyId, ld: lossDate, rd: today, lt: lossType, d: description, s: Const.CLM_OPEN, t: stamp});
                addActivity(ctx, newId, "Created", "First notice of loss (" + lossType + ") recorded as " + claimNo + ".");
                FraudService.rescore(ctx, newId);
                ctx.audit("claim", newId, "claim.fnol", Audit.OK, claimNo + " on policy " + policy.policy_no);
            });
            return newId;
        }

        /** The loss must fall inside the covered period. A cancelled policy covers up to and including its cancel date. */
        private static function checkCovered(policy:Object, lossDate:String):void {
            var status:String = String(policy.status);
            if (status != Const.POL_ACTIVE && status != Const.POL_CANCELLED && status != Const.POL_EXPIRED && status != Const.POL_RENEWED) {
                throw AppError.state("A claim can only be filed on an Active, Cancelled, Expired or Renewed policy.");
            }
            if (lossDate < String(policy.effective_date)) {
                throw AppError.validation("The loss date is before the policy effective date.");
            }
            var coverageEnd:String = String(policy.expiration_date);
            if (status == Const.POL_CANCELLED && policy.cancel_date != null) {
                coverageEnd = String(policy.cancel_date);
            }
            if (lossDate > coverageEnd) {
                throw AppError.validation("The loss date is after the end of coverage (" + coverageEnd + ").");
            }
        }

        public static function assign(ctx:Context, id:Number, username:String):void {
            ctx.require(Permission.CLAIM_WRITE);
            var db:Database = ctx.db;
            var assignee:String = Validate.required(username, "User");
            db.tx(function():void {
                loadClaim(db, id);
                var activeUser:* = db.scalar("SELECT id FROM app_user WHERE username = :u AND active = 1", {u: assignee});
                if (activeUser == null) {
                    throw AppError.validation("The user must be an existing, active user.");
                }
                db.exec("UPDATE claim SET assigned_to = :u WHERE id = :id", {u: assignee, id: id});
                addActivity(ctx, id, "Assigned", "Assigned to " + assignee + ".");
                ctx.audit("claim", id, "claim.assign", Audit.OK, assignee);
            });
        }

        public static function addNote(ctx:Context, id:Number, note:String):void {
            ctx.require(Permission.CLAIM_WRITE);
            var text:String = Validate.required(note, "Note");
            Validate.maxLen(text, 2000, "Note");
            ctx.db.tx(function():void {
                loadClaim(ctx.db, id);
                addActivity(ctx, id, "Note", text);
                ctx.audit("claim", id, "claim.note", Audit.OK, null);
            });
        }

        public static function fraudReview(ctx:Context, claimId:Number, flag:Boolean, note:String):void {
            ctx.require(Permission.CLAIM_FRAUD);
            var reason:String = Validate.required(note, "Note");
            Validate.maxLen(reason, 1000, "Note");
            ctx.db.tx(function():void {
                loadClaim(ctx.db, claimId);
                ctx.db.exec("UPDATE claim SET fraud_flag = :f WHERE id = :id", {f: flag ? 1 : 0, id: claimId});
                addActivity(ctx, claimId, "Fraud", (flag ? "Fraud flag set by review: " : "Fraud flag cleared by review: ") + reason);
                ctx.audit("claim", claimId, "claim.fraud.review", Audit.OK, flag ? "flag set" : "flag cleared");
            });
        }

        // ---------------------------------------------------------------- status workflow

        public static function review(ctx:Context, id:Number):void {
            ctx.require(Permission.CLAIM_WRITE);
            ctx.db.tx(function():void {
                moveTo(ctx, loadClaim(ctx.db, id), Const.CLM_REVIEW, "claim.review", "");
            });
        }

        public static function approve(ctx:Context, id:Number):void {
            ctx.require(Permission.CLAIM_WRITE);
            ctx.db.tx(function():void {
                var claim:Object = loadClaim(ctx.db, id);
                assertMove(claim, Const.CLM_APPROVED);
                if (reserveOf(ctx.db, id, Const.RES_INDEMNITY) <= 0) {
                    throw AppError.validation("An Indemnity reserve greater than zero is required before a claim can be approved.");
                }
                moveTo(ctx, claim, Const.CLM_APPROVED, "claim.approve", "");
            });
        }

        public static function deny(ctx:Context, id:Number, reason:String):void {
            ctx.require(Permission.CLAIM_WRITE);
            var why:String = Validate.required(reason, "Reason");
            Validate.maxLen(why, 1000, "Reason");
            ctx.db.tx(function():void {
                var claim:Object = loadClaim(ctx.db, id);
                assertMove(claim, Const.CLM_DENIED);
                if (openPaymentCount(ctx.db, id) > 0) {
                    throw AppError.state("The claim still has Pending or Approved payments. Void them first.");
                }
                releaseReserves(ctx.db, id);
                moveTo(ctx, claim, Const.CLM_DENIED, "claim.deny", why);
            });
        }

        public static function close(ctx:Context, id:Number):void {
            ctx.require(Permission.CLAIM_WRITE);
            ctx.db.tx(function():void {
                var claim:Object = loadClaim(ctx.db, id);
                assertMove(claim, Const.CLM_CLOSED);
                if (openPaymentCount(ctx.db, id) > 0) {
                    throw AppError.state("The claim still has Pending or Approved payments. Issue or void them first.");
                }
                releaseReserves(ctx.db, id);
                moveTo(ctx, claim, Const.CLM_CLOSED, "claim.close", "");
            });
        }

        public static function reopen(ctx:Context, id:Number, reason:String):void {
            ctx.require(Permission.CLAIM_WRITE);
            var why:String = Validate.required(reason, "Reason");
            Validate.maxLen(why, 1000, "Reason");
            ctx.db.tx(function():void {
                moveTo(ctx, loadClaim(ctx.db, id), Const.CLM_REOPENED, "claim.reopen", why);
            });
        }

        private static function assertMove(claim:Object, toStatus:String):void {
            var fromStatus:String = String(claim.status);
            if (!canTransition(fromStatus, toStatus)) {
                throw AppError.state("A claim that is " + fromStatus + " cannot be moved to " + toStatus + ".");
            }
        }

        /** The only place that writes claim.status. closed_date is set on Closed and cleared on Reopened. */
        private static function moveTo(ctx:Context, claim:Object, toStatus:String, action:String, text:String):void {
            assertMove(claim, toStatus);
            var fromStatus:String = String(claim.status);
            var closedDate:* = claim.closed_date;
            if (toStatus == Const.CLM_CLOSED) {
                closedDate = DateUtil.today();
            } else if (toStatus == Const.CLM_REOPENED) {
                closedDate = null;
            }
            var claimId:Number = Number(claim.id);
            ctx.db.exec("UPDATE claim SET status = :s, closed_date = :cd WHERE id = :id", {s: toStatus, cd: closedDate, id: claimId});
            addActivity(ctx, claimId, "Status", fromStatus + " to " + toStatus + (text.length > 0 ? ": " + text : ""));
            ctx.audit("claim", claimId, action, Audit.OK, fromStatus + " -> " + toStatus);
        }

        private static function releaseReserves(db:Database, claimId:Number):void {
            db.exec("UPDATE reserve SET amount_cents = 0, updated_at = :t WHERE claim_id = :c", {t: DateUtil.stamp(), c: claimId});
            db.exec("UPDATE claim SET reserve_cents = 0 WHERE id = :c", {c: claimId});
        }

        // ---------------------------------------------------------------- reserves

        public static function setReserve(ctx:Context, claimId:Number, reserveType:String, amountCents:Number):void {
            ctx.require(Permission.CLAIM_RESERVE);
            var db:Database = ctx.db;
            Validate.oneOf(reserveType, RESERVE_TYPES, "Reserve type");
            Validate.nonNegativeCents(amountCents, "Reserve");
            var claim:Object = loadClaim(db, claimId);
            var claimStatus:String = String(claim.status);
            if (claimStatus == Const.CLM_CLOSED || claimStatus == Const.CLM_DENIED) {
                throw AppError.state("Reserves cannot be changed on a " + claimStatus + " claim. Reopen it first.");
            }
            var oldAmount:Number = reserveOf(db, claimId, reserveType);
            var newTotal:Number = Number(claim.reserve_cents) - oldAmount + amountCents;
            // Only an increase is gated, so a manager is never needed to lower an oversized reserve.
            if (amountCents > oldAmount && newTotal * 2 > Number(claim.tiv_cents)) {
                ctx.require(Permission.CLAIM_PAY_APPROVE);
            }
            var committed:Number = committedCents(db, claimId, reserveType);
            if (amountCents < committed) {
                throw new AppError("The " + reserveType + " reserve cannot be lower than the " + Money.fmt(committed) +
                    " already paid or pending.", AppError.LIMIT);
            }
            db.tx(function():void {
                var changed:int = db.exec("UPDATE reserve SET amount_cents = :a, updated_at = :t WHERE claim_id = :c AND reserve_type = :r",
                    {a: amountCents, t: DateUtil.stamp(), c: claimId, r: reserveType});
                if (changed == 0) {
                    db.exec("INSERT INTO reserve (claim_id, reserve_type, amount_cents, updated_at) VALUES (:c, :r, :a, :t)",
                        {c: claimId, r: reserveType, a: amountCents, t: DateUtil.stamp()});
                }
                db.exec("UPDATE claim SET reserve_cents = (SELECT COALESCE(SUM(amount_cents), 0) FROM reserve WHERE claim_id = :c) WHERE id = :c",
                    {c: claimId});
                addActivity(ctx, claimId, "Reserve", reserveType + " reserve changed from " + Money.fmt(oldAmount) + " to " + Money.fmt(amountCents) + ".");
                FraudService.rescore(ctx, claimId);
                ctx.audit("claim", claimId, "claim.reserve", Audit.OK, reserveType + " " + oldAmount + " -> " + amountCents);
            });
        }

        // ---------------------------------------------------------------- payments

        public static function requestPayment(ctx:Context, claimId:Number, payee:String, paymentType:String, amountCents:Number):Number {
            ctx.require(Permission.CLAIM_PAY);
            var db:Database = ctx.db;
            Validate.oneOf(paymentType, PAYMENT_TYPES, "Payment type");
            var payeeName:String = Validate.required(payee, "Payee");
            Validate.maxLen(payeeName, 100, "Payee");
            Validate.noControl(payeeName, "Payee");
            Validate.positiveCents(amountCents, "Amount");
            var newId:Number = 0;
            db.tx(function():void {
                var claim:Object = loadClaim(db, claimId);
                var claimStatus:String = String(claim.status);
                if (claimStatus == Const.CLM_CLOSED || claimStatus == Const.CLM_DENIED) {
                    throw AppError.state("Payments cannot be requested on a " + claimStatus + " claim.");
                }
                if (paymentType == Const.PAY_INDEMNITY && claimStatus != Const.CLM_APPROVED) {
                    throw AppError.state("Indemnity payments need an Approved claim.");
                }
                var remaining:Number = reserveOf(db, claimId, paymentType) - committedCents(db, claimId, paymentType);
                if (amountCents > remaining) {
                    throw new AppError("The amount is more than the remaining " + paymentType + " reserve of " +
                        Money.fmt(Math.max(remaining, 0)) + ".", AppError.LIMIT);
                }
                var needsApproval:Boolean = amountCents > Config.getNumber(db, Config.CLAIM_PAY_APPROVAL_CENTS);
                newId = db.insert("INSERT INTO claim_payment (claim_id, payee, payment_type, amount_cents, status, requested_by, created_at) " +
                    "VALUES (:c, :p, :pt, :a, :s, :u, :t)",
                    {c: claimId, p: payeeName, pt: paymentType, a: amountCents, s: needsApproval ? Const.PAY_PENDING : Const.PAY_APPROVED,
                        u: ctx.username, t: DateUtil.stamp()});
                addActivity(ctx, claimId, "Payment", paymentType + " payment of " + Money.fmt(amountCents) + " to " + payeeName +
                    (needsApproval ? " requested and waiting for approval." : " requested and approved."));
                ctx.audit("claim", claimId, "claim.payment.request", Audit.OK, "payment " + newId + " " + (needsApproval ? "Pending" : "Approved"));
            });
            return newId;
        }

        public static function approvePayment(ctx:Context, paymentId:Number):void {
            ctx.require(Permission.CLAIM_PAY_APPROVE);
            var db:Database = ctx.db;
            db.tx(function():void {
                var pay:Object = loadPayment(db, paymentId);
                if (String(pay.status) != Const.PAY_PENDING) {
                    throw AppError.state("Only a Pending payment can be approved.");
                }
                if (pay.requested_by != null && String(pay.requested_by) == ctx.username) {
                    throw new AppError("A payment cannot be approved by the person who requested it.", AppError.DENIED);
                }
                db.exec("UPDATE claim_payment SET status = :s, approved_by = :u WHERE id = :id",
                    {s: Const.PAY_APPROVED, u: ctx.username, id: paymentId});
                addActivity(ctx, Number(pay.claim_id), "Payment", "Payment " + paymentId + " of " + Money.fmt(Number(pay.amount_cents)) + " approved.");
                ctx.audit("claim", Number(pay.claim_id), "claim.payment.approve", Audit.OK, "payment " + paymentId);
            });
        }

        /** Rejecting a Pending payment and cancelling an Approved one are the same operation. */
        public static function voidPayment(ctx:Context, paymentId:Number, reason:String):void {
            // An approver rejects, the payer cancels; either permission is enough. require() still runs first for the session check.
            ctx.require(ctx.can(Permission.CLAIM_PAY_APPROVE) ? Permission.CLAIM_PAY_APPROVE : Permission.CLAIM_PAY);
            var why:String = Validate.required(reason, "Reason");
            Validate.maxLen(why, 1000, "Reason");
            var db:Database = ctx.db;
            db.tx(function():void {
                var pay:Object = loadPayment(db, paymentId);
                var payStatus:String = String(pay.status);
                if (payStatus != Const.PAY_PENDING && payStatus != Const.PAY_APPROVED) {
                    throw AppError.state("Only a Pending or Approved payment can be voided.");
                }
                db.exec("UPDATE claim_payment SET status = :s WHERE id = :id", {s: Const.PAY_VOID, id: paymentId});
                addActivity(ctx, Number(pay.claim_id), "Payment", "Payment " + paymentId + " voided: " + why);
                ctx.audit("claim", Number(pay.claim_id), "claim.payment.void", Audit.OK, "payment " + paymentId);
            });
        }

        public static function issuePayment(ctx:Context, paymentId:Number):void {
            ctx.require(Permission.CLAIM_PAY);
            ctx.db.tx(function():void {
                issueOne(ctx, paymentId);
            });
        }

        /** Runs inside the caller's transaction. */
        private static function issueOne(ctx:Context, paymentId:Number):void {
            var db:Database = ctx.db;
            var pay:Object = loadPayment(db, paymentId);
            if (String(pay.status) != Const.PAY_APPROVED) {
                throw AppError.state("Only an Approved payment can be issued.");
            }
            var claimId:Number = Number(pay.claim_id);
            var kind:String = String(pay.payment_type);
            var amount:Number = Number(pay.amount_cents);
            if (issuedCents(db, claimId, kind) + amount > reserveOf(db, claimId, kind)) {
                throw new AppError("Issuing this payment would make the total paid more than the " + kind + " reserve.", AppError.LIMIT);
            }
            db.exec("UPDATE claim_payment SET status = :s, issued_date = :d WHERE id = :id", {s: Const.PAY_ISSUED, d: DateUtil.today(), id: paymentId});
            db.exec("UPDATE claim SET paid_cents = paid_cents + :a WHERE id = :c", {a: amount, c: claimId});
            addActivity(ctx, claimId, "Payment", "Payment " + paymentId + " of " + Money.fmt(amount) + " issued.");
            ctx.audit("claim", claimId, "claim.payment.issue", Audit.OK, "payment " + paymentId + " " + amount);
        }

        public static function recordRecovery(ctx:Context, claimId:Number, source:String, amountCents:Number):Number {
            ctx.require(Permission.CLAIM_PAY);
            var db:Database = ctx.db;
            var sourceName:String = Validate.required(source, "Source");
            Validate.maxLen(sourceName, 100, "Source");
            Validate.noControl(sourceName, "Source");
            Validate.positiveCents(amountCents, "Amount");
            var newId:Number = 0;
            db.tx(function():void {
                var claim:Object = loadClaim(db, claimId);
                if (Number(claim.recovery_cents) + amountCents > Number(claim.paid_cents)) {
                    throw new AppError("Total recoveries cannot be more than the " + Money.fmt(Number(claim.paid_cents)) + " paid on this claim.", AppError.LIMIT);
                }
                newId = db.insert("INSERT INTO claim_payment (claim_id, payee, payment_type, amount_cents, status, requested_by, issued_date, created_at) " +
                    "VALUES (:c, :p, :pt, :a, :s, :u, :d, :t)",
                    {c: claimId, p: sourceName, pt: Const.PAY_RECOVERY, a: amountCents, s: Const.PAY_ISSUED, u: ctx.username,
                        d: DateUtil.today(), t: DateUtil.stamp()});
                db.exec("UPDATE claim SET recovery_cents = recovery_cents + :a WHERE id = :c", {a: amountCents, c: claimId});
                addActivity(ctx, claimId, "Recovery", "Recovery of " + Money.fmt(amountCents) + " from " + sourceName + " recorded.");
                ctx.audit("claim", claimId, "claim.recovery", Audit.OK, "payment " + newId + " " + amountCents);
            });
            return newId;
        }

        // ---------------------------------------------------------------- job hooks

        /** HOOK. Issues every Approved payment (below-threshold ones are never seen by an approver). A bad row is logged and skipped. */
        public static function issueApprovedPayments(ctx:Context):int {
            var rows:Array = ctx.db.query("SELECT id FROM claim_payment WHERE status = :s ORDER BY id", {s: Const.PAY_APPROVED});
            var issued:int = 0;
            for (var i:int = 0; i < rows.length; i++) {
                if (issueSafely(ctx, Number(rows[i].id))) {
                    issued++;
                }
            }
            return issued;
        }

        private static function issueSafely(ctx:Context, paymentId:Number):Boolean {
            try {
                ctx.db.tx(function():void {
                    issueOne(ctx, paymentId);
                });
                return true;
            } catch (e:Error) {
                Log.error(ctx.db, "ClaimService.issueApprovedPayments", "Payment " + paymentId + " was skipped: " + e.message);
                return false;
            }
        }

        /**
         * HOOK. Open claims with a reserve and no person-made change for STALE_RESERVE_DAYS get one Diary task.
         * TaskService.addSystem skips a claim that already has an Open task, so a second run creates nothing.
         */
        public static function flagStaleReserves(ctx:Context):int {
            var db:Database = ctx.db;
            var cutoff:String = DateUtil.addDays(DateUtil.today(), -Config.getInt(db, Config.STALE_RESERVE_DAYS)) + " 00:00:00";
            var rows:Array = db.query("SELECT id, claim_no, assigned_to, reserve_cents, updated_at FROM claim " +
                "WHERE status NOT IN ('Closed', 'Denied') AND reserve_cents > 0 AND updated_at < :cut ORDER BY id", {cut: cutoff});
            var flagged:int = 0;
            for (var i:int = 0; i < rows.length; i++) {
                if (flagOne(ctx, rows[i])) {
                    flagged++;
                }
            }
            return flagged;
        }

        private static function flagOne(ctx:Context, row:Object):Boolean {
            var taskId:Number = 0;
            try {
                ctx.db.tx(function():void {
                    taskId = TaskService.addSystem(ctx.db, Const.TASK_DIARY, "Stale reserve on " + row.claim_no,
                        "Reserve of " + Money.fmt(Number(row.reserve_cents)) + " has not been reviewed since " + String(row.updated_at).substr(0, 10) +
                        ". Review it, update it or close the claim.",
                        DateUtil.today(), row.assigned_to == null ? null : String(row.assigned_to), "Claim", Number(row.id));
                    if (taskId > 0) {
                        ctx.audit("claim", Number(row.id), "claim.stale.reserve", Audit.OK, "diary task " + taskId);
                    }
                });
            } catch (e:Error) {
                Log.error(ctx.db, "ClaimService.flagStaleReserves", "Claim " + row.claim_no + " was skipped: " + e.message);
                return false;
            }
            return taskId > 0;
        }

        // ---------------------------------------------------------------- shared helpers

        private static function loadClaim(db:Database, id:Number):Object {
            var row:Object = db.one(SELECT_CLAIM + "WHERE c.id = :id", {id: id});
            if (row == null) {
                throw AppError.notFound("Claim");
            }
            return row;
        }

        private static function loadPayment(db:Database, paymentId:Number):Object {
            var row:Object = db.one("SELECT * FROM claim_payment WHERE id = :id", {id: paymentId});
            if (row == null) {
                throw AppError.notFound("Payment");
            }
            return row;
        }

        private static function reserveOf(db:Database, claimId:Number, reserveType:String):Number {
            return Number(db.scalar("SELECT COALESCE(SUM(amount_cents), 0) FROM reserve WHERE claim_id = :c AND reserve_type = :r",
                {c: claimId, r: reserveType}));
        }

        /** Issued, Approved and Pending payments of one type: the part of the reserve already spoken for. */
        private static function committedCents(db:Database, claimId:Number, paymentType:String):Number {
            return Number(db.scalar("SELECT COALESCE(SUM(amount_cents), 0) FROM claim_payment " +
                "WHERE claim_id = :c AND payment_type = :t AND status IN ('Pending', 'Approved', 'Issued')", {c: claimId, t: paymentType}));
        }

        private static function issuedCents(db:Database, claimId:Number, paymentType:String):Number {
            return Number(db.scalar("SELECT COALESCE(SUM(amount_cents), 0) FROM claim_payment " +
                "WHERE claim_id = :c AND payment_type = :t AND status = 'Issued'", {c: claimId, t: paymentType}));
        }

        private static function openPaymentCount(db:Database, claimId:Number):int {
            return int(db.scalar("SELECT COUNT(*) FROM claim_payment WHERE claim_id = :c AND status IN ('Pending', 'Approved')", {c: claimId}));
        }

        /** Also moves claim.updated_at, because an activity row means a person handled the claim. */
        private static function addActivity(ctx:Context, claimId:Number, kind:String, text:String):void {
            var stamp:String = DateUtil.stamp();
            ctx.db.insert("INSERT INTO claim_activity (claim_id, ts, username, kind, note) VALUES (:c, :ts, :u, :k, :n)",
                {c: claimId, ts: stamp, u: ctx.username, k: kind, n: text});
            ctx.db.exec("UPDATE claim SET updated_at = :ts WHERE id = :c", {ts: stamp, c: claimId});
        }
    }
}
