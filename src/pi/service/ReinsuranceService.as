package pi.service {
    import pi.core.AppError;
    import pi.core.Audit;
    import pi.core.Const;
    import pi.core.DateUtil;
    import pi.core.Money;
    import pi.core.Validate;
    import pi.security.Context;
    import pi.security.Permission;

    /**
     * Treaties and the cessions made against them. Every method is static.
     *
     * Cession formulas (all integer cents, half-up rounding):
     *  - QuotaShare: ceded premium = mulBp(premium, cession_bp); ceded limit = mulBp(tiv, cession_bp).
     *  - Surplus: the treaty takes the slice of TIV between retention and retention + limit.
     *    slice = max(0, min(tiv, retention + limit) - retention); the ceded share of the risk is slice / tiv.
     *    ceded premium = round(premium x slice / tiv); ceded limit = slice. The premium product is formed before the
     *    division so the only rounding is the final one.
     */
    public class ReinsuranceService {
        private static const TREATY_KINDS:Array = [Const.TREATY_QUOTA, Const.TREATY_SURPLUS];

        public static function treaties(ctx:Context):Array {
            ctx.require(Permission.POLICY_READ);
            return ctx.db.query("SELECT * FROM treaty ORDER BY name");
        }

        public static function createTreaty(ctx:Context, f:Object):Number {
            ctx.require(Permission.REINSURANCE);
            if (f == null) {
                throw AppError.validation("Treaty details are required.");
            }
            var name:String = Validate.required(f.name, "Treaty name");
            Validate.maxLen(name, 80, "Treaty name");
            Validate.noControl(name, "Treaty name");
            var kind:String = Validate.oneOf(String(f.kind), TREATY_KINDS, "Treaty kind");
            var bp:int = Validate.intRange(f.cessionBp == null ? 0 : f.cessionBp, 0, 10000, "Cession (basis points)");
            var retention:Number = Validate.nonNegativeCents(Number(f.retentionCents), "Retention");
            var limit:Number = Validate.nonNegativeCents(Number(f.limitCents), "Treaty limit");
            var effective:String = Validate.date(String(f.effectiveDate), "Effective date");
            var expiry:String = Validate.date(String(f.expiryDate), "Expiry date");
            if (expiry <= effective) {
                throw AppError.validation("The expiry date must be after the effective date.");
            }
            if (kind == Const.TREATY_QUOTA && bp < 1) {
                throw AppError.validation("A quota share needs a cession of at least 1 basis point.");
            }
            if (kind == Const.TREATY_SURPLUS && limit < 1) {
                throw AppError.validation("A surplus treaty needs a limit greater than zero.");
            }
            return ctx.db.tx(function():Number {
                if (Number(ctx.db.scalar("SELECT COUNT(*) FROM treaty WHERE name = :n", {n: name})) > 0) {
                    throw new AppError("A treaty with that name already exists.", AppError.CONFLICT);
                }
                var id:Number = ctx.db.insert("INSERT INTO treaty (name, kind, cession_bp, retention_cents, limit_cents, effective_date, expiry_date, active) " +
                    "VALUES (:name, :kind, :bp, :ret, :lim, :eff, :exp, 1)",
                    {name: name, kind: kind, bp: bp, ret: retention, lim: limit, eff: effective, exp: expiry});
                ctx.audit("treaty", id, "treaty.create", Audit.OK, name + " " + kind);
                return id;
            });
        }

        public static function setTreatyActive(ctx:Context, id:Number, active:Boolean):void {
            ctx.require(Permission.REINSURANCE);
            ctx.db.tx(function():void {
                var changed:int = ctx.db.exec("UPDATE treaty SET active = :a WHERE id = :id", {a: active ? 1 : 0, id: id});
                if (changed == 0) {
                    throw AppError.notFound("Treaty");
                }
                ctx.audit("treaty", id, active ? "treaty.activate" : "treaty.deactivate", Audit.OK, null);
            });
        }

        public static function cessionsFor(ctx:Context, policyId:Number):Array {
            ctx.require(Permission.POLICY_READ);
            return ctx.db.query("SELECT c.*, t.name AS treaty_name, t.kind AS treaty_kind FROM cession c " +
                "JOIN treaty t ON t.id = c.treaty_id WHERE c.policy_id = :pid ORDER BY c.id", {pid: policyId});
        }

        public static function treatySummary(ctx:Context, treatyId:Number):Object {
            ctx.require(Permission.POLICY_READ);
            if (ctx.db.one("SELECT id FROM treaty WHERE id = :id", {id: treatyId}) == null) {
                throw AppError.notFound("Treaty");
            }
            var row:Object = ctx.db.one("SELECT COUNT(*) AS policies, COALESCE(SUM(ceded_premium_cents), 0) AS prem, " +
                "COALESCE(SUM(ceded_limit_cents), 0) AS lim FROM cession WHERE treaty_id = :id", {id: treatyId});
            return {policies: int(row.policies), cededPremiumCents: Number(row.prem), cededLimitCents: Number(row.lim)};
        }

        /**
         * HOOK. Cedes a bound policy to the first active treaty (lowest id) covering its effective date. A policy is
         * ceded at most once: if any cession exists the call does nothing, so a treaty that was switched off after
         * binding cannot cause a second cession of the same risk. No matching treaty is normal, not an error.
         */
        public static function cede(ctx:Context, policyId:Number):void {
            var pol:Object = ctx.db.one("SELECT id, premium_cents, tiv_cents, effective_date FROM policy WHERE id = :id", {id: policyId});
            if (pol == null) {
                throw AppError.notFound("Policy");
            }
            var treaty:Object = ctx.db.one("SELECT * FROM treaty WHERE active = 1 AND effective_date <= :d AND expiry_date >= :d2 " +
                "ORDER BY id LIMIT 1", {d: pol.effective_date, d2: pol.effective_date});
            if (treaty == null) {
                return;
            }
            var premium:Number = Number(pol.premium_cents);
            var tiv:Number = Number(pol.tiv_cents);
            var cededPremium:Number;
            var cededLimit:Number;
            if (String(treaty.kind) == Const.TREATY_QUOTA) {
                cededPremium = Money.mulBp(premium, Number(treaty.cession_bp));
                cededLimit = Money.mulBp(tiv, Number(treaty.cession_bp));
            } else {
                var ceiling:Number = Math.min(tiv, Number(treaty.retention_cents) + Number(treaty.limit_cents));
                var share:Number = Math.max(0, ceiling - Number(treaty.retention_cents));
                if (share == 0) {
                    return;
                }
                cededPremium = Money.round(premium * share / tiv);
                cededLimit = share;
            }
            ctx.db.tx(function():void {
                if (Number(ctx.db.scalar("SELECT COUNT(*) FROM cession WHERE policy_id = :pid", {pid: policyId})) > 0) {
                    return;
                }
                var id:Number = ctx.db.insert("INSERT INTO cession (treaty_id, policy_id, ceded_premium_cents, ceded_limit_cents, created_at) " +
                    "VALUES (:tid, :pid, :prem, :lim, :ts)",
                    {tid: treaty.id, pid: policyId, prem: cededPremium, lim: cededLimit, ts: DateUtil.stamp()});
                ctx.audit("cession", id, "cession.create", Audit.OK,
                    "policy " + policyId + " treaty " + treaty.name + " premium " + Money.plain(cededPremium));
            });
        }

        /** HOOK. Removes the policy's cessions (used on cancellation); the row is re-created by cede() if the policy is reinstated. */
        public static function reverse(ctx:Context, policyId:Number):void {
            ctx.db.tx(function():void {
                var removed:int = ctx.db.exec("DELETE FROM cession WHERE policy_id = :pid", {pid: policyId});
                if (removed > 0) {
                    ctx.audit("policy", policyId, "cession.reverse", Audit.OK, removed + " rows");
                }
            });
        }
    }
}
