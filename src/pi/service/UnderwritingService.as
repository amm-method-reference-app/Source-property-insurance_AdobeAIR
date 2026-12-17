package pi.service {
    import pi.core.AppError;
    import pi.core.Audit;
    import pi.core.Config;
    import pi.core.Const;
    import pi.core.DateUtil;
    import pi.core.Money;
    import pi.core.Validate;
    import pi.db.Database;
    import pi.security.Context;
    import pi.security.Permission;

    /**
     * Referral rules and decisions, and the moratorium list that blocks binding.
     *
     * A referral is raised by PolicyService.submit (status Referred, referral Pending). A decision moves both rows in
     * one transaction: approval returns the policy to Quote so it can be bound; a decline makes it Declined (terminal).
     * The decider must be a different user than the requester, so nobody approves their own submission.
     */
    public class UnderwritingService {
        /** SQL for a display name; the customer table must be aliased as c. Shared so policy and referral lists agree. */
        public static const CUSTOMER_NAME:String = "CASE WHEN c.cust_type = 'Business' THEN c.org_name " +
            "ELSE trim(COALESCE(c.first_name, '') || ' ' || COALESCE(c.last_name, '')) END";
        private static const MAX_NOTE:int = 500;

        /**
         * The reason text (reasons joined by "; ") when the policy must be referred, otherwise null. Rules: TIV above
         * REFERRAL_TIV_CENTS, risk score at or above REFERRAL_RISK, or flood zone V. The score is recomputed from the
         * property's rating inputs rather than read from the stored cache, so a factor change is seen immediately.
         */
        public static function needsReferral(db:Database, policy:Object, property:Object):String {
            var reasons:Array = [];
            var tiv:Number = Number(policy.tiv_cents);
            var tivLimit:Number = Config.getNumber(db, Config.REFERRAL_TIV_CENTS);
            if (tiv > tivLimit) {
                reasons.push("TIV " + Money.fmt(tiv) + " is above " + Money.fmt(tivLimit));
            }
            var score:int = RatingService.riskScore(db, property);
            var scoreLimit:int = Config.getInt(db, Config.REFERRAL_RISK);
            if (score >= scoreLimit) {
                reasons.push("risk score " + score + " is at or above " + scoreLimit);
            }
            if (String(property.flood_zone) == "V") {
                reasons.push("flood zone V");
            }
            return reasons.length == 0 ? null : reasons.join("; ");
        }

        /** The first active moratorium covering the state, ZIP and date, or null. A blank zip_prefix covers the whole state. */
        public static function moratoriumApplies(db:Database, state:String, zip:String, date:String):Object {
            return db.one("SELECT * FROM moratorium WHERE active = 1 AND state = :state AND start_date <= :day " +
                "AND end_date >= :day AND (zip_prefix IS NULL OR zip_prefix = '' OR substr(:zip, 1, length(zip_prefix)) = zip_prefix) " +
                "ORDER BY id LIMIT 1",
                {state: state, day: date, zip: zip});
        }

        /** An empty status lists every referral, newest first. */
        public static function referrals(ctx:Context, status:String):Array {
            ctx.require(Permission.POLICY_READ);
            var wanted:String = Validate.trim(status);
            var p:Object = {};
            var where:String = "";
            if (wanted.length > 0) {
                Validate.oneOf(wanted, [Const.REF_PENDING, Const.REF_APPROVED, Const.REF_DECLINED], "Status");
                where = " WHERE r.status = :status";
                p.status = wanted;
            }
            return ctx.db.query("SELECT r.*, p.policy_no, " + CUSTOMER_NAME + " AS customer_name FROM referral r " +
                "JOIN policy p ON p.id = r.policy_id JOIN customer c ON c.id = p.customer_id" + where +
                " ORDER BY r.id DESC LIMIT " + Config.boundedLimit(ctx.db, 0), p);
        }

        public static function decide(ctx:Context, referralId:Number, approve:Boolean, note:String):void {
            ctx.require(Permission.REFERRAL_DECIDE);
            Validate.id(referralId, "Referral");
            var text:String = Validate.trim(note);
            if (!approve && text.length == 0) {
                throw AppError.validation("A note is required when declining a referral.");
            }
            Validate.maxLen(text, MAX_NOTE, "Note");
            ctx.db.tx(function():void {
                var ref:Object = ctx.db.one("SELECT * FROM referral WHERE id = :id", {id: referralId});
                if (ref == null) {
                    throw AppError.notFound("Referral");
                }
                if (String(ref.status) != Const.REF_PENDING) {
                    throw AppError.state("This referral has already been decided.");
                }
                if (ref.requested_by != null && String(ref.requested_by) == ctx.username) {
                    throw AppError.validation("You cannot decide a referral you requested.");
                }
                var next:String = approve ? Const.POL_QUOTE : Const.POL_DECLINED;
                var moved:int = ctx.db.exec("UPDATE policy SET status = :next, updated_at = :ts WHERE id = :pid AND status = 'Referred'",
                    {next: next, ts: DateUtil.stamp(), pid: ref.policy_id});
                if (moved == 0) {
                    throw AppError.state("The policy is no longer waiting for a decision.");
                }
                ctx.db.exec("UPDATE referral SET status = :status, decided_by = :by, decision_note = :note, decided_at = :ts " +
                    "WHERE id = :id",
                    {status: approve ? Const.REF_APPROVED : Const.REF_DECLINED, by: ctx.username,
                        note: text.length == 0 ? null : text, ts: DateUtil.stamp(), id: referralId});
                ctx.audit("referral", referralId, approve ? "referral.approve" : "referral.decline", Audit.OK,
                    "policy " + ref.policy_id + (text.length == 0 ? "" : ": " + text));
            });
        }

        public static function moratoria(ctx:Context):Array {
            ctx.require(Permission.POLICY_READ);
            return ctx.db.query("SELECT * FROM moratorium ORDER BY active DESC, start_date DESC, id DESC");
        }

        public static function addMoratorium(ctx:Context, state:String, zipPrefix:String, peril:String,
                                             startDate:String, endDate:String, note:String):Number {
            ctx.require(Permission.RATING_ADMIN);
            var st:String = Validate.state(state);
            var prefix:String = Validate.trim(zipPrefix);
            if (prefix.length > 0 && !/^\d{1,5}$/.test(prefix)) {
                throw AppError.validation("ZIP prefix must be one to five digits.");
            }
            var what:String = Validate.required(peril, "Peril");
            Validate.maxLen(what, 40, "Peril");
            Validate.noControl(what, "Peril");
            var from:String = Validate.date(startDate, "Start date");
            var until:String = Validate.date(endDate, "End date");
            if (until < from) {
                throw AppError.validation("The end date cannot be before the start date.");
            }
            var text:String = Validate.trim(note);
            Validate.maxLen(text, MAX_NOTE, "Note");
            return ctx.db.tx(function():Number {
                var id:Number = ctx.db.insert("INSERT INTO moratorium (state, zip_prefix, peril, start_date, end_date, active, note) " +
                    "VALUES (:state, :zip, :peril, :sd, :ed, 1, :note)",
                    {state: st, zip: prefix.length == 0 ? null : prefix, peril: what, sd: from, ed: until,
                        note: text.length == 0 ? null : text});
                ctx.audit("moratorium", id, "moratorium.add", Audit.OK,
                    st + (prefix.length == 0 ? "" : " " + prefix) + " " + what + " " + from + " to " + until);
                return id;
            });
        }

        public static function setMoratoriumActive(ctx:Context, id:Number, active:Boolean):void {
            ctx.require(Permission.RATING_ADMIN);
            Validate.id(id, "Moratorium");
            ctx.db.tx(function():void {
                var row:Object = ctx.db.one("SELECT id FROM moratorium WHERE id = :id", {id: id});
                if (row == null) {
                    throw AppError.notFound("Moratorium");
                }
                ctx.db.exec("UPDATE moratorium SET active = :a WHERE id = :id", {a: active ? 1 : 0, id: id});
                ctx.audit("moratorium", id, active ? "moratorium.activate" : "moratorium.deactivate", Audit.OK, null);
            });
        }
    }
}
