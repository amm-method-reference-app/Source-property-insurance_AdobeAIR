package pi.test {
    import pi.core.DateUtil;
    import pi.core.Ref;
    import pi.db.Database;

    /**
     * Direct-SQL rows for the billing and reinsurance suites, so they do not depend on PolicyService.
     * Only literal SQL from test code is passed to countWhere; it is never built from user text.
     */
    public class BillingFixture {
        /** Creates customer + property + policy and returns the policy id. The customer is "Ada Lovelace". */
        public static function policy(db:Database, premiumCents:Number, effective:String = "2012-03-15", agent:String = "AG07",
                                      status:String = "Active", tivCents:Number = 30000000):Number {
            var now:String = DateUtil.stamp();
            var customerId:Number = db.insert("INSERT INTO customer (ref, cust_type, first_name, last_name, address1, city, state, zip, created_at, updated_at) " +
                "VALUES (:ref, 'Individual', 'Ada', 'Lovelace', '1 Test Way', 'Austin', 'TX', '73301', :t, :t2)",
                {ref: Ref.next(db, Ref.CUSTOMER), t: now, t2: now});
            var propertyId:Number = db.insert("INSERT INTO property (customer_id, address1, city, state, zip, construction, roof_type, year_built, sq_ft, replacement_cents, created_at, updated_at) " +
                "VALUES (:cid, '1 Test Way', 'Austin', 'TX', '73301', 'Frame', 'Asphalt', 1990, 1800, 30000000, :t, :t2)",
                {cid: customerId, t: now, t2: now});
            return db.insert("INSERT INTO policy (policy_no, customer_id, property_id, status, effective_date, expiration_date, term_months, premium_cents, tiv_cents, deductible_cents, agent_code, created_at, updated_at) " +
                "VALUES (:no, :cid, :pid, :status, :eff, :exp, 12, :prem, :tiv, 100000, :agent, :t, :t2)",
                {no: Ref.next(db, Ref.POLICY), cid: customerId, pid: propertyId, status: status, eff: effective,
                    exp: DateUtil.addMonths(effective, 12), prem: premiumCents, tiv: tivCents,
                    agent: agent == "" ? null : agent, t: now, t2: now});
        }

        public static function customerOf(db:Database, policyId:Number):Number {
            return Number(db.scalar("SELECT customer_id FROM policy WHERE id = :id", {id: policyId}));
        }

        public static function policyNo(db:Database, policyId:Number):String {
            return String(db.scalar("SELECT policy_no FROM policy WHERE id = :id", {id: policyId}));
        }

        /** An invoice with an exact state; the caller keeps paid_cents and status consistent. */
        public static function invoice(db:Database, policyId:Number, amountCents:Number, dueDate:String,
                                       paidCents:Number = 0, status:String = "Open"):Number {
            return db.insert("INSERT INTO invoice (invoice_no, policy_id, customer_id, installment_no, installments_total, due_date, amount_cents, paid_cents, status, created_at) " +
                "VALUES (:no, :pid, :cid, 1, 1, :due, :amt, :paid, :status, :t)",
                {no: Ref.next(db, Ref.INVOICE), pid: policyId, cid: customerOf(db, policyId), due: dueDate,
                    amt: amountCents, paid: paidCents, status: status, t: DateUtil.stamp()});
        }

        public static function treaty(db:Database, name:String, kind:String, cessionBp:int, retentionCents:Number,
                                      limitCents:Number, effective:String, expiry:String, active:int = 1):Number {
            return db.insert("INSERT INTO treaty (name, kind, cession_bp, retention_cents, limit_cents, effective_date, expiry_date, active) " +
                "VALUES (:name, :kind, :bp, :ret, :lim, :eff, :exp, :active)",
                {name: name, kind: kind, bp: cessionBp, ret: retentionCents, lim: limitCents, eff: effective, exp: expiry, active: active});
        }

        public static function invoiceRow(db:Database, id:Number):Object {
            return db.one("SELECT * FROM invoice WHERE id = :id", {id: id});
        }

        public static function countWhere(db:Database, table:String, where:String):int {
            return int(db.scalar("SELECT COUNT(*) FROM " + table + " WHERE " + where));
        }
    }
}
