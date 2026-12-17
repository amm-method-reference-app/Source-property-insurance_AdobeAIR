package pi.test {
    import pi.core.Const;
    import pi.core.DateUtil;
    import pi.db.Database;
    import pi.security.Context;
    import pi.service.ClaimService;

    /**
     * Rows for the claim suites. Customers, properties, policies and raw claims are inserted with plain SQL so these tests
     * do not depend on PolicyService; only approvedClaim and openClaim go through ClaimService on purpose.
     * With the fixed test clock (2012-03-15) the default policy is Active, 2011-06-01 to 2012-06-01, TIV 500,000.00.
     */
    public class ClaimFixture {
        public static const TIV:Number = 50000000;

        public static function customer(db:Database):Number {
            var n:int = TestSupport.count(db, "customer") + 1;
            var stamp:String = DateUtil.stamp();
            return db.insert("INSERT INTO customer (ref, cust_type, first_name, last_name, address1, city, state, zip, status, created_at, updated_at) " +
                "VALUES (:ref, 'Individual', 'Ann', :last, '1 Main St', 'Austin', 'TX', '78701', 'Active', :t, :t)",
                {ref: "CUS-T" + n, last: "Tester" + n, t: stamp});
        }

        /** A policy on a new property. Pass customerId to put several policies on one customer. */
        public static function policy(db:Database, status:String = "Active", effective:String = "2011-06-01", expiration:String = "2012-06-01",
                                      tivCents:Number = 50000000, customerId:Number = 0, cancelDate:String = null):Number {
            var cust:Number = customerId > 0 ? customerId : customer(db);
            var stamp:String = DateUtil.stamp();
            var propertyId:Number = db.insert("INSERT INTO property (customer_id, address1, city, state, zip, construction, roof_type, year_built, " +
                "sq_ft, stories, flood_zone, protection_class, replacement_cents, risk_score, risk_tier, created_at, updated_at) " +
                "VALUES (:c, '1 Main St', 'Austin', 'TX', '78701', 'Frame', 'Asphalt', 1990, 2000, 1, 'X', 5, 30000000, 10, 'Low', :t, :t)",
                {c: cust, t: stamp});
            return db.insert("INSERT INTO policy (policy_no, customer_id, property_id, status, effective_date, expiration_date, term_months, " +
                "premium_cents, tiv_cents, deductible_cents, endorsement_no, cancel_date, created_at, updated_at) " +
                "VALUES (:no, :c, :p, :s, :e, :x, 12, 100000, :tiv, 100000, 0, :cd, :t, :t)",
                {no: "POL-T" + (TestSupport.count(db, "policy") + 1), c: cust, p: propertyId, s: status, e: effective, x: expiration,
                    tiv: tivCents, cd: cancelDate, t: stamp});
        }

        /** A claim row written directly (no service rules). reserveCents > 0 also writes the Indemnity reserve row. */
        public static function claimRow(db:Database, policyId:Number, lossDate:String = "2012-03-01", lossType:String = "Water",
                                        reportedDate:String = "2012-03-15", status:String = "Open", reserveCents:Number = 0):Number {
            var stamp:String = DateUtil.stamp();
            var id:Number = db.insert("INSERT INTO claim (claim_no, policy_id, loss_date, reported_date, loss_type, description, status, " +
                "reserve_cents, created_at, updated_at) VALUES (:no, :p, :ld, :rd, :lt, 'Test loss', :s, :r, :t, :t)",
                {no: "CLM-T" + (TestSupport.count(db, "claim") + 1), p: policyId, ld: lossDate, rd: reportedDate, lt: lossType,
                    s: status, r: reserveCents, t: stamp});
            if (reserveCents > 0) {
                db.insert("INSERT INTO reserve (claim_id, reserve_type, amount_cents, updated_at) VALUES (:c, 'Indemnity', :a, :t)",
                    {c: id, a: reserveCents, t: stamp});
            }
            return id;
        }

        /** An Open claim made through ClaimService.fnol by the given context (needs claim.write). */
        public static function openClaim(ctx:Context, policyId:Number, lossDate:String = "2012-03-01", lossType:String = "Water"):Number {
            return ClaimService.fnol(ctx, {policyId: policyId, lossDate: lossDate, lossType: lossType, description: "Roof leak"});
        }

        /** An Approved claim with an Indemnity reserve, built through the services as an Adjuster. */
        public static function approvedClaim(db:Database, policyId:Number, indemnityCents:Number):Number {
            var adj:Context = TestSupport.ctxFor(db, Const.ROLE_ADJUSTER);
            var id:Number = openClaim(adj, policyId);
            ClaimService.setReserve(adj, id, Const.RES_INDEMNITY, indemnityCents);
            ClaimService.review(adj, id);
            ClaimService.approve(adj, id);
            return id;
        }

        public static function claimStatus(db:Database, claimId:Number):String {
            return String(db.scalar("SELECT status FROM claim WHERE id = :id", {id: claimId}));
        }

        public static function field(db:Database, claimId:Number, column:String):* {
            return db.scalar("SELECT " + column + " FROM claim WHERE id = :id", {id: claimId});
        }
    }
}
