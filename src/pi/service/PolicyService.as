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
     * Policy lifecycle: quote, referral submission, bind, endorse, cancel, reinstate, renew and the due-date jobs.
     *
     * Premium arithmetic (integer cents; Money.round is applied once per step):
     *  - Each coverage premium and the full-term rated premium come from RatingService.worksheet. The coverage rows
     *    hold the rated premiums; policy.premium_cents holds the BILLED total for the term.
     *  - Endorsement change = round((newRated - oldRated) x daysLeft / termDays), where daysLeft = expiration minus
     *    the endorsement date and termDays = expiration minus the effective date. It is posted via applyPremiumChange
     *    and added to premium_cents, so premium_cents always equals what billing holds.
     *  - Cancellation refund = round(premium_cents x daysLeft / termDays), daysLeft = expiration minus the cancel date.
     *    Reinstatement re-bills the same amount, recomputed from the stored cancel_date.
     *
     * Status changes go only through the pairs in MOVES. Each change is a guarded UPDATE (WHERE status = previous), so
     * a concurrent change fails as CONFLICT instead of being overwritten. Expiration needs no renewal check: bind()
     * marks the original Renewed when its renewal binds, so a policy with a bound renewal is no longer Active.
     */
    public class PolicyService {
        /** Legal status moves as "from>to". A requote keeps the status and is not a move. Declined and Renewed are terminal. */
        private static const MOVES:Array = [
            Const.POL_QUOTE + ">" + Const.POL_REFERRED, Const.POL_QUOTE + ">" + Const.POL_BOUND,
            Const.POL_QUOTE + ">" + Const.POL_ACTIVE, Const.POL_REFERRED + ">" + Const.POL_QUOTE,
            Const.POL_REFERRED + ">" + Const.POL_DECLINED, Const.POL_BOUND + ">" + Const.POL_ACTIVE,
            Const.POL_BOUND + ">" + Const.POL_CANCELLED, Const.POL_ACTIVE + ">" + Const.POL_CANCELLED,
            Const.POL_ACTIVE + ">" + Const.POL_EXPIRED, Const.POL_ACTIVE + ">" + Const.POL_RENEWED,
            Const.POL_EXPIRED + ">" + Const.POL_RENEWED, Const.POL_CANCELLED + ">" + Const.POL_ACTIVE,
            Const.POL_CANCELLED + ">" + Const.POL_BOUND
        ];
        private static const POLICY_VIEW:String = "SELECT p.*, " + UnderwritingService.CUSTOMER_NAME + " AS customer_name, " +
            "pr.address1 AS property_address, pr.city AS property_city, pr.state AS property_state, pr.zip AS property_zip " +
            "FROM policy p JOIN customer c ON c.id = p.customer_id JOIN property pr ON pr.id = p.property_id";
        private static const MAX_BACKDATE_DAYS:int = 90;
        private static const MAX_TERM_MONTHS:int = 24;

        public static function canTransition(fromStatus:String, toStatus:String):Boolean {
            return MOVES.indexOf(fromStatus + ">" + toStatus) >= 0;
        }

        public static function search(ctx:Context, text:String, status:String, customerId:Number = 0, limit:int = 0):Array {
            ctx.require(Permission.POLICY_READ);
            var where:Array = [];
            var p:Object = {};
            var term:String = Validate.trim(text);
            Validate.maxLen(term, 100, "Search text");
            if (term.length > 0) {
                where.push("(p.policy_no LIKE :term ESCAPE '\\' OR c.first_name LIKE :term ESCAPE '\\' " +
                    "OR c.last_name LIKE :term ESCAPE '\\' OR c.org_name LIKE :term ESCAPE '\\')");
                p.term = "%" + Database.likeEscape(term) + "%";
            }
            var wanted:String = Validate.trim(status);
            if (wanted.length > 0) {
                Validate.oneOf(wanted, Const.POLICY_STATUSES, "Status");
                where.push("p.status = :status");
                p.status = wanted;
            }
            if (customerId > 0) {
                where.push("p.customer_id = :cid");
                p.cid = customerId;
            }
            return ctx.db.query(POLICY_VIEW + (where.length > 0 ? " WHERE " + where.join(" AND ") : "") +
                " ORDER BY p.id DESC LIMIT " + Config.boundedLimit(ctx.db, limit), p);
        }

        public static function get(ctx:Context, id:Number):Object {
            ctx.require(Permission.POLICY_READ);
            var row:Object = ctx.db.one(POLICY_VIEW + " WHERE p.id = :id", {id: id});
            if (row == null) {
                throw AppError.notFound("Policy");
            }
            return row;
        }

        public static function coverages(ctx:Context, id:Number):Array {
            ctx.require(Permission.POLICY_READ);
            loadPolicy(ctx.db, id);
            return ctx.db.query("SELECT * FROM coverage WHERE policy_id = :id ORDER BY id", {id: id});
        }

        public static function createQuote(ctx:Context, propertyId:Number, effectiveDate:String, termMonths:int,
                                           coverages:Array, agentCode:String):Number {
            ctx.require(Permission.POLICY_WRITE);
            Validate.id(propertyId, "Property");
            var eff:String = Validate.date(effectiveDate, "Effective date");
            if (DateUtil.daysBetween(eff, DateUtil.today()) > MAX_BACKDATE_DAYS) {
                throw AppError.validation("The effective date cannot be more than " + MAX_BACKDATE_DAYS + " days in the past.");
            }
            var term:int = Validate.intRange(termMonths, 1, MAX_TERM_MONTHS, "Term in months");
            var covs:Array = cleanCoverages(coverages);
            var agent:String = cleanAgent(agentCode);
            return ctx.db.tx(function():Number {
                var prop:Object = loadProperty(ctx.db, propertyId);
                var customer:Object = ctx.db.one("SELECT status FROM customer WHERE id = :id", {id: prop.customer_id});
                if (String(customer.status) != Const.CUST_ACTIVE) {
                    throw AppError.validation("Quotes can only be written for an active customer.");
                }
                return insertQuote(ctx, prop, eff, term, covs, agent, 0);
            });
        }

        /**
         * Re-prices a quote with new coverages. The status stays Quote. An approval covers the terms it was given on, so
         * when the new terms need referral again, a fresh Pending referral is raised (status Referred) instead of
         * keeping the old approval.
         */
        public static function requote(ctx:Context, id:Number, coverages:Array):void {
            ctx.require(Permission.POLICY_WRITE);
            var covs:Array = cleanCoverages(coverages);
            ctx.db.tx(function():void {
                var pol:Object = loadPolicy(ctx.db, id);
                if (String(pol.status) != Const.POL_QUOTE) {
                    throw AppError.state("Only a quote can be re-priced.");
                }
                var prop:Object = loadProperty(ctx.db, Number(pol.property_id));
                var ws:Object = RatingService.worksheet(ctx.db, prop, covs, int(pol.term_months));
                storeWorksheet(ctx.db, id, ws, ws.premiumCents);
                ctx.audit("policy", id, "policy.requote", Audit.OK, "premium " + Money.plain(Number(ws.premiumCents)));
                var reason:String = UnderwritingService.needsReferral(ctx.db, loadPolicy(ctx.db, id), prop);
                if (reason != null && approvalCovers(ctx.db, pol)) {
                    raiseReferral(ctx, id, reason);
                }
            });
        }

        /**
         * Returns the new status: Referred when UnderwritingService.needsReferral gives a reason and no approval covers the
         * quote yet, otherwise Quote. An approval that is already on file is not asked for again.
         */
        public static function submit(ctx:Context, id:Number):String {
            ctx.require(Permission.POLICY_WRITE);
            return ctx.db.tx(function():String {
                var pol:Object = loadPolicy(ctx.db, id);
                if (String(pol.status) != Const.POL_QUOTE) {
                    throw AppError.state("Only a quote can be submitted.");
                }
                var reason:String = UnderwritingService.needsReferral(ctx.db, pol, loadProperty(ctx.db, Number(pol.property_id)));
                if (reason == null || approvalCovers(ctx.db, pol)) {
                    ctx.audit("policy", id, "policy.submit", Audit.OK, reason == null ? "no referral needed" : "referral already approved");
                    return Const.POL_QUOTE;
                }
                raiseReferral(ctx, id, reason);
                return Const.POL_REFERRED;
            });
        }

        /**
         * Quote with no referral needed, or with a referral approval that is still current, becomes Active when the
         * effective date has arrived and Bound otherwise. Billing, commission and reinsurance are set up in the same
         * transaction; a failure in any of them leaves the quote a quote.
         */
        public static function bind(ctx:Context, id:Number, installments:int):void {
            ctx.require(Permission.POLICY_BIND);
            var count:int = Validate.intRange(installments, 1, Config.getInt(ctx.db, Config.MAX_INSTALLMENTS), "Installments");
            ctx.db.tx(function():void {
                var pol:Object = loadPolicy(ctx.db, id);
                var status:String = String(pol.status);
                if (status == Const.POL_REFERRED) {
                    throw AppError.state("This policy is waiting for an underwriting decision.");
                }
                if (status != Const.POL_QUOTE) {
                    throw AppError.state("Only a quote can be bound.");
                }
                var prop:Object = loadProperty(ctx.db, Number(pol.property_id));
                var today:String = DateUtil.today();
                if (UnderwritingService.moratoriumApplies(ctx.db, String(prop.state), String(prop.zip), today) != null) {
                    throw AppError.state("A moratorium applies to this property, so it cannot be bound.");
                }
                if (UnderwritingService.needsReferral(ctx.db, pol, prop) != null && !approvalCovers(ctx.db, pol)) {
                    throw AppError.state("This quote needs underwriting referral. Submit it and wait for an approval before binding.");
                }
                var next:String = String(pol.effective_date) <= today ? Const.POL_ACTIVE : Const.POL_BOUND;
                moveStatus(ctx, id, Const.POL_QUOTE, next);
                if (pol.renewal_of != null) {
                    markRenewed(ctx, Number(pol.renewal_of));
                }
                BillingService.createInstallments(ctx, id, count);
                BillingService.accrueCommission(ctx, id);
                ReinsuranceService.cede(ctx, id);
                ctx.audit("policy", id, "policy.bind", Audit.OK, next + ", " + count + " installments");
            });
        }

        public static function endorse(ctx:Context, id:Number, coverages:Array, effectiveDate:String):void {
            ctx.require(Permission.POLICY_WRITE);
            var covs:Array = cleanCoverages(coverages);
            var eff:String = Validate.date(effectiveDate, "Endorsement date");
            ctx.db.tx(function():void {
                var pol:Object = loadPolicy(ctx.db, id);
                var status:String = String(pol.status);
                if (status != Const.POL_ACTIVE && status != Const.POL_BOUND) {
                    throw AppError.state("Only an active or bound policy can be endorsed.");
                }
                if (eff < String(pol.effective_date) || eff >= String(pol.expiration_date)) {
                    throw AppError.validation("The endorsement date must fall inside the policy term.");
                }
                var oldRated:Number = Number(ctx.db.scalar("SELECT COALESCE(SUM(premium_cents), 0) FROM coverage WHERE policy_id = :id", {id: id}));
                var ws:Object = RatingService.worksheet(ctx.db, loadProperty(ctx.db, Number(pol.property_id)), covs, int(pol.term_months));
                var delta:Number = proRata(Number(ws.premiumCents) - oldRated, pol, eff);
                storeWorksheet(ctx.db, id, ws, Number(pol.premium_cents) + delta);
                ctx.db.exec("UPDATE policy SET endorsement_no = endorsement_no + 1 WHERE id = :id", {id: id});
                BillingService.applyPremiumChange(ctx, id, delta);
                ctx.audit("policy", id, "policy.endorse", Audit.OK,
                    "endorsement " + (Number(pol.endorsement_no) + 1) + " from " + eff + " change " + Money.plain(delta));
            });
        }

        public static function cancel(ctx:Context, id:Number, cancelDate:String, reason:String):void {
            ctx.require(Permission.POLICY_WRITE);
            var cd:String = Validate.date(cancelDate, "Cancel date");
            var why:String = Validate.required(reason, "Cancellation reason");
            Validate.maxLen(why, 200, "Cancellation reason");
            Validate.noControl(why, "Cancellation reason");
            ctx.db.tx(function():void {
                var pol:Object = loadPolicy(ctx.db, id);
                var status:String = String(pol.status);
                if (status != Const.POL_ACTIVE && status != Const.POL_BOUND) {
                    throw AppError.state("Only an active or bound policy can be cancelled.");
                }
                if (cd < String(pol.effective_date) || cd >= String(pol.expiration_date)) {
                    throw AppError.validation("The cancel date must fall inside the policy term.");
                }
                var refund:Number = proRata(Number(pol.premium_cents), pol, cd);
                moveStatus(ctx, id, status, Const.POL_CANCELLED);
                ctx.db.exec("UPDATE policy SET cancel_date = :cd, cancel_reason = :why WHERE id = :id", {cd: cd, why: why, id: id});
                BillingService.applyPremiumChange(ctx, id, -refund);
                BillingService.reverseCommission(ctx, id);
                ReinsuranceService.reverse(ctx, id);
                ctx.audit("policy", id, "policy.cancel", Audit.OK, cd + " refund " + Money.plain(refund));
            });
        }

        /** Cancelled policies only, within REINSTATE_WINDOW_DAYS of the cancel date and before expiration. */
        public static function reinstate(ctx:Context, id:Number):void {
            ctx.require(Permission.POLICY_BIND);
            ctx.db.tx(function():void {
                var pol:Object = loadPolicy(ctx.db, id);
                if (String(pol.status) != Const.POL_CANCELLED || pol.cancel_date == null) {
                    throw AppError.state("Only a cancelled policy can be reinstated.");
                }
                var cd:String = String(pol.cancel_date);
                var today:String = DateUtil.today();
                if (DateUtil.daysBetween(cd, today) > Config.getInt(ctx.db, Config.REINSTATE_WINDOW_DAYS)) {
                    throw AppError.state("The reinstatement window for this cancellation has closed.");
                }
                if (String(pol.expiration_date) < today) {
                    throw AppError.state("The policy term has ended, so it cannot be reinstated.");
                }
                var refund:Number = proRata(Number(pol.premium_cents), pol, cd);
                var next:String = String(pol.effective_date) <= today ? Const.POL_ACTIVE : Const.POL_BOUND;
                moveStatus(ctx, id, Const.POL_CANCELLED, next);
                ctx.db.exec("UPDATE policy SET cancel_date = NULL, cancel_reason = NULL WHERE id = :id", {id: id});
                BillingService.applyPremiumChange(ctx, id, refund);
                BillingService.accrueCommission(ctx, id);
                ReinsuranceService.cede(ctx, id);
                ctx.audit("policy", id, "policy.reinstate", Audit.OK, next + " re-billed " + Money.plain(refund));
            });
        }

        /** Creates the renewal Quote for an Active policy inside its RENEWAL_LEAD_DAYS window. Returns the new policy id. */
        public static function renew(ctx:Context, id:Number):Number {
            ctx.require(Permission.POLICY_WRITE);
            return ctx.db.tx(function():Number {
                var pol:Object = loadPolicy(ctx.db, id);
                if (String(pol.status) != Const.POL_ACTIVE) {
                    throw AppError.state("Only an active policy can be renewed.");
                }
                var days:int = DateUtil.daysBetween(DateUtil.today(), String(pol.expiration_date));
                if (days < 0 || days > Config.getInt(ctx.db, Config.RENEWAL_LEAD_DAYS)) {
                    throw AppError.state("This policy is outside its renewal window.");
                }
                return createRenewal(ctx, id);
            });
        }

        // ---------------------------------------------------------------- HOOKs for jobs (no require; each row is its own transaction)

        /** HOOK. Returns the number of renewal Quotes created. */
        public static function renewDue(ctx:Context):int {
            var today:String = DateUtil.today();
            var limit:String = DateUtil.addDays(today, Config.getInt(ctx.db, Config.RENEWAL_LEAD_DAYS));
            var rows:Array = ctx.db.query("SELECT p.id FROM policy p WHERE p.status = 'Active' " +
                "AND p.expiration_date >= :today AND p.expiration_date <= :limit " +
                "AND NOT EXISTS (SELECT 1 FROM policy r WHERE r.renewal_of = p.id) ORDER BY p.id",
                {today: today, limit: limit});
            return eachDue(ctx, rows, "PolicyService.renewDue", function(policyId:Number):void {
                createRenewal(ctx, policyId);
            });
        }

        /** HOOK. Active policies whose expiration date has passed become Expired. Returns the number changed. */
        public static function expireDue(ctx:Context):int {
            var rows:Array = ctx.db.query("SELECT id FROM policy WHERE status = 'Active' AND expiration_date < :today ORDER BY id",
                {today: DateUtil.today()});
            return eachDue(ctx, rows, "PolicyService.expireDue", function(policyId:Number):void {
                moveStatus(ctx, policyId, Const.POL_ACTIVE, Const.POL_EXPIRED);
                ctx.audit("policy", policyId, "policy.expire", Audit.OK, null);
            });
        }

        /** HOOK. Bound policies whose effective date has arrived become Active. Returns the number changed. */
        public static function activateDue(ctx:Context):int {
            var rows:Array = ctx.db.query("SELECT id FROM policy WHERE status = 'Bound' AND effective_date <= :today ORDER BY id",
                {today: DateUtil.today()});
            return eachDue(ctx, rows, "PolicyService.activateDue", function(policyId:Number):void {
                moveStatus(ctx, policyId, Const.POL_BOUND, Const.POL_ACTIVE);
                ctx.audit("policy", policyId, "policy.activate", Audit.OK, null);
            });
        }

        // ---------------------------------------------------------------- helpers

        /** Runs step for each row, each in its own transaction. A failing row is logged and skipped. */
        private static function eachDue(ctx:Context, rows:Array, source:String, step:Function):int {
            var done:int = 0;
            for (var i:int = 0; i < rows.length; i++) {
                if (runRow(ctx, Number(rows[i].id), source, step)) {
                    done++;
                }
            }
            return done;
        }

        /**
         * One row's transaction. A failure is logged and reported as false, unless this job was itself called inside a
         * caller's transaction, in which case the error propagates so that the caller's rollback happens.
         */
        private static function runRow(ctx:Context, policyId:Number, source:String, step:Function):Boolean {
            try {
                ctx.db.tx(function():void {
                    step(policyId);
                });
                return true;
            } catch (e:Error) {
                if (ctx.db.inTransaction) {
                    throw e;
                }
                Log.error(ctx.db, source, "Policy " + policyId + " was skipped: " + e.message);
                return false;
            }
        }

        private static function createRenewal(ctx:Context, originalId:Number):Number {
            var orig:Object = loadPolicy(ctx.db, originalId);
            if (ctx.db.one("SELECT id FROM policy WHERE renewal_of = :id", {id: originalId}) != null) {
                throw new AppError("This policy already has a renewal.", AppError.CONFLICT);
            }
            var rows:Array = ctx.db.query("SELECT code, limit_cents, deductible_cents FROM coverage WHERE policy_id = :id ORDER BY id",
                {id: originalId});
            var covs:Array = [];
            for (var i:int = 0; i < rows.length; i++) {
                covs.push({code: rows[i].code, limitCents: Number(rows[i].limit_cents), deductibleCents: Number(rows[i].deductible_cents)});
            }
            var agent:String = orig.agent_code == null ? null : String(orig.agent_code);
            var newId:Number = insertQuote(ctx, loadProperty(ctx.db, Number(orig.property_id)), String(orig.expiration_date),
                int(orig.term_months), covs, agent, originalId);
            ctx.audit("policy", originalId, "policy.renew", Audit.OK, "renewal quote " + newId);
            return newId;
        }

        /** Inserts a Quote with its rated coverages. Runs inside the caller's transaction. */
        private static function insertQuote(ctx:Context, prop:Object, effective:String, term:int, covs:Array,
                                            agent:String, renewalOf:Number):Number {
            var ts:String = DateUtil.stamp();
            var id:Number = ctx.db.insert("INSERT INTO policy (policy_no, customer_id, property_id, status, effective_date, " +
                "expiration_date, term_months, renewal_of, agent_code, created_at, updated_at, created_by) " +
                "VALUES (:no, :cid, :pid, 'Quote', :eff, :exp, :term, :renew, :agent, :ts, :ts2, :by)",
                {no: Ref.next(ctx.db, Ref.POLICY), cid: prop.customer_id, pid: prop.id, eff: effective,
                    exp: DateUtil.addMonths(effective, term), term: term, renew: renewalOf > 0 ? renewalOf : null,
                    agent: agent, ts: ts, ts2: ts, by: ctx.username});
            var ws:Object = RatingService.worksheet(ctx.db, prop, covs, term);
            storeWorksheet(ctx.db, id, ws, ws.premiumCents);
            ctx.audit("policy", id, "policy.quote", Audit.OK, "premium " + Money.plain(Number(ws.premiumCents)));
            return id;
        }

        /**
         * Replaces the coverage rows and the policy totals with a worksheet result. The caller passes the premium to
         * store: the rated total for a quote, but the billed total (rated plus endorsements) for a bound policy.
         */
        private static function storeWorksheet(db:Database, policyId:Number, ws:Object, premiumCents:Number):void {
            db.exec("DELETE FROM coverage WHERE policy_id = :id", {id: policyId});
            var rows:Array = ws.coverages;
            for (var i:int = 0; i < rows.length; i++) {
                db.exec("INSERT INTO coverage (policy_id, code, limit_cents, deductible_cents, premium_cents) " +
                    "VALUES (:pid, :code, :lim, :ded, :prem)",
                    {pid: policyId, code: rows[i].code, lim: rows[i].limitCents, ded: rows[i].deductibleCents, prem: rows[i].premiumCents});
            }
            db.exec("UPDATE policy SET premium_cents = :prem, tiv_cents = :tiv, deductible_cents = :ded, updated_at = :ts WHERE id = :id",
                {prem: premiumCents, tiv: ws.tivCents, ded: ws.deductibleCents, ts: DateUtil.stamp(), id: policyId});
        }

        /** Validates the coverage list and returns clean {code, limitCents, deductibleCents} rows. Dwelling is mandatory. */
        private static function cleanCoverages(input:Array):Array {
            if (input == null || input.length == 0) {
                throw AppError.validation("At least one coverage is required.");
            }
            var out:Array = [];
            var codes:Array = [];
            for (var i:int = 0; i < input.length; i++) {
                var raw:Object = input[i];
                if (raw == null) {
                    throw AppError.validation("A coverage row is empty.");
                }
                var code:String = Validate.oneOf(String(raw.code), Const.COVERAGE_CODES, "Coverage");
                if (codes.indexOf(code) >= 0) {
                    throw AppError.validation("Coverage " + code + " is listed more than once.");
                }
                codes.push(code);
                out.push({code: code,
                    limitCents: Validate.positiveCents(Number(raw.limitCents), code + " limit"),
                    deductibleCents: Validate.nonNegativeCents(Number(raw.deductibleCents == null ? 0 : raw.deductibleCents), code + " deductible")});
            }
            if (codes.indexOf(Const.COV_DWELLING) < 0) {
                throw AppError.validation("Dwelling coverage is required.");
            }
            return out;
        }

        private static function cleanAgent(value:String):String {
            var s:String = Validate.trim(value);
            Validate.maxLen(s, 20, "Agent code");
            Validate.noControl(s, "Agent code");
            return s.length == 0 ? null : s;
        }

        /** A status change that is allowed by MOVES and still matches the row's current status. */
        private static function moveStatus(ctx:Context, id:Number, fromStatus:String, toStatus:String):void {
            if (!canTransition(fromStatus, toStatus)) {
                throw AppError.state("A policy cannot move from " + fromStatus + " to " + toStatus + ".");
            }
            var changed:int = ctx.db.exec("UPDATE policy SET status = :next, updated_at = :ts WHERE id = :id AND status = :prev",
                {next: toStatus, ts: DateUtil.stamp(), id: id, prev: fromStatus});
            if (changed == 0) {
                throw new AppError("The policy changed while this action ran. Reload it and try again.", AppError.CONFLICT);
            }
        }

        /** The original of a renewal becomes Renewed when the renewal binds. An original that cannot move (e.g. Cancelled) is left alone. */
        private static function markRenewed(ctx:Context, originalId:Number):void {
            var orig:Object = loadPolicy(ctx.db, originalId);
            if (canTransition(String(orig.status), Const.POL_RENEWED)) {
                moveStatus(ctx, originalId, String(orig.status), Const.POL_RENEWED);
            }
        }

        /** Only the latest referral counts, so a newer Pending or Declined one overrides an older approval. */
        private static function approvalCovers(db:Database, pol:Object):Boolean {
            var ref:Object = db.one("SELECT status FROM referral WHERE policy_id = :id ORDER BY id DESC LIMIT 1", {id: pol.id});
            return ref != null && String(ref.status) == Const.REF_APPROVED;
        }

        /** Records a Pending referral and moves the quote to Referred. Runs inside the caller's transaction. */
        private static function raiseReferral(ctx:Context, id:Number, reason:String):void {
            ctx.db.insert("INSERT INTO referral (policy_id, reason, status, requested_by, created_at) VALUES (:pid, :reason, 'Pending', :by, :ts)",
                {pid: id, reason: reason, by: ctx.username, ts: DateUtil.stamp()});
            moveStatus(ctx, id, Const.POL_QUOTE, Const.POL_REFERRED);
            ctx.audit("policy", id, "policy.referral", Audit.OK, reason);
        }

        /** Pro-rata share of an amount for the days from fromDate to expiration, over the full term. */
        private static function proRata(amount:Number, pol:Object, fromDate:String):Number {
            var termDays:int = DateUtil.daysBetween(String(pol.effective_date), String(pol.expiration_date));
            var daysLeft:int = DateUtil.daysBetween(fromDate, String(pol.expiration_date));
            return Money.round(amount * daysLeft / termDays);
        }

        private static function loadPolicy(db:Database, id:Number):Object {
            var row:Object = db.one("SELECT * FROM policy WHERE id = :id", {id: id});
            if (row == null) {
                throw AppError.notFound("Policy");
            }
            return row;
        }

        private static function loadProperty(db:Database, propertyId:Number):Object {
            var row:Object = db.one("SELECT * FROM property WHERE id = :id", {id: propertyId});
            if (row == null) {
                throw AppError.notFound("Property");
            }
            return row;
        }
    }
}
