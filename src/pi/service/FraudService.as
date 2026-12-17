package pi.service {
    import pi.core.AppError;
    import pi.core.Audit;
    import pi.core.Config;
    import pi.core.DateUtil;
    import pi.core.Log;
    import pi.core.Money;
    import pi.db.Database;
    import pi.security.Context;

    /**
     * Rule-based fraud indicators for claims (a sample heuristic, not a model). Every rule adds a fixed weight and the
     * weights add up to exactly 100, so the score needs no cap:
     *   loss 0..30 days after the policy effective date  +25
     *   report filed more than 30 days after the loss     +20
     *   loss type Theft or Fire                            +15
     *   2 or more other claims on the same policy or customer with a loss date in the 12 months up to this loss  +25
     *   reserve above 50% of the policy TIV               +15
     * All methods are static. rescore and rescoreOpen are HOOKs (no permission check; the caller has already authorized).
     * Rescoring deliberately does not touch claim.updated_at, because the stale-reserve job reads that column as
     * "last handled by a person".
     */
    public class FraudService {
        private static const W_EARLY_LOSS:int = 25;
        private static const W_LATE_REPORT:int = 20;
        private static const W_LOSS_TYPE:int = 15;
        private static const W_PRIOR_CLAIMS:int = 25;
        private static const W_BIG_RESERVE:int = 15;

        /** Pure rules plus reads. `claim` and `policy` use column names (loss_date, reported_date, loss_type, reserve_cents, id; effective_date, tiv_cents, customer_id, id). */
        public static function evaluate(db:Database, claim:Object, policy:Object):Object {
            var score:int = 0;
            var reasons:Array = [];
            var lossDate:String = String(claim.loss_date);

            var sinceEffective:int = DateUtil.daysBetween(String(policy.effective_date), lossDate);
            if (sinceEffective >= 0 && sinceEffective <= 30) {
                score += W_EARLY_LOSS;
                reasons.push("Loss occurred " + sinceEffective + " day(s) after the policy effective date.");
            }

            var reportLag:int = DateUtil.daysBetween(lossDate, String(claim.reported_date));
            if (reportLag > 30) {
                score += W_LATE_REPORT;
                reasons.push("Claim was reported " + reportLag + " days after the loss.");
            }

            var lossType:String = String(claim.loss_type);
            if (lossType == "Theft" || lossType == "Fire") {
                score += W_LOSS_TYPE;
                reasons.push(lossType + " losses carry a higher fraud risk.");
            }

            var selfId:Number = claim.id == null ? 0 : Number(claim.id);
            var priorCount:int = int(db.scalar(
                "SELECT COUNT(*) FROM claim WHERE id <> :self AND loss_date >= :fromDate AND loss_date <= :toDate " +
                "AND (policy_id = :pid OR policy_id IN (SELECT id FROM policy WHERE customer_id = :cust))",
                {self: selfId, fromDate: DateUtil.addMonths(lossDate, -12), toDate: lossDate,
                    pid: Number(policy.id), cust: Number(policy.customer_id)}));
            if (priorCount >= 2) {
                score += W_PRIOR_CLAIMS;
                reasons.push(priorCount + " other claims on this policy or customer in the 12 months before the loss.");
            }

            var reserve:Number = Number(claim.reserve_cents);
            var tiv:Number = Number(policy.tiv_cents);
            if (reserve > 0 && reserve * 2 > tiv) {
                score += W_BIG_RESERVE;
                reasons.push("Reserve " + Money.fmt(reserve) + " is more than half of the insured value " + Money.fmt(tiv) + ".");
            }
            return {score: score, reasons: reasons};
        }

        /** HOOK. Stores the score, raises (never clears) the flag at the threshold, and returns the evaluate() result. */
        public static function rescore(ctx:Context, claimId:Number):Object {
            var db:Database = ctx.db;
            var claim:Object = db.one("SELECT * FROM claim WHERE id = :id", {id: claimId});
            if (claim == null) {
                throw AppError.notFound("Claim");
            }
            var policy:Object = db.one("SELECT * FROM policy WHERE id = :id", {id: claim.policy_id});
            if (policy == null) {
                throw AppError.notFound("Policy");
            }
            var result:Object = evaluate(db, claim, policy);
            var score:int = int(result.score);
            var wasFlagged:Boolean = int(claim.fraud_flag) == 1;
            var raise:Boolean = !wasFlagged && score >= Config.getInt(db, Config.FRAUD_THRESHOLD);
            // Nothing is written when nothing changed, so a daily job does not flood the audit trail.
            if (score != int(claim.fraud_score) || raise) {
                db.tx(function():void {
                    db.exec("UPDATE claim SET fraud_score = :s, fraud_flag = :f WHERE id = :id",
                        {s: score, f: (wasFlagged || raise) ? 1 : 0, id: claimId});
                    if (raise) {
                        db.exec("INSERT INTO claim_activity (claim_id, ts, username, kind, note) VALUES (:c, :ts, :u, 'Fraud', :n)",
                            {c: claimId, ts: DateUtil.stamp(), u: ctx.username,
                                n: "Fraud flag raised at score " + score + ": " + (result.reasons as Array).join(" ")});
                    }
                    ctx.audit("claim", claimId, raise ? "fraud.flag" : "fraud.rescore", Audit.OK, "score " + score);
                });
            }
            return result;
        }

        /** HOOK. Rescores every claim that is not Closed or Denied; a bad row is logged and skipped. Returns the number rescored. */
        public static function rescoreOpen(ctx:Context):int {
            var rows:Array = ctx.db.query("SELECT id FROM claim WHERE status NOT IN ('Closed', 'Denied') ORDER BY id");
            var done:int = 0;
            for (var i:int = 0; i < rows.length; i++) {
                if (rescoreSafely(ctx, Number(rows[i].id))) {
                    done++;
                }
            }
            return done;
        }

        private static function rescoreSafely(ctx:Context, claimId:Number):Boolean {
            try {
                rescore(ctx, claimId);
                return true;
            } catch (e:Error) {
                Log.error(ctx.db, "FraudService.rescoreOpen", "Claim " + claimId + " was skipped: " + e.message);
                return false;
            }
        }
    }
}
