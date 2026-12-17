package pi.test {
    import pi.core.AppError;
    import pi.core.Clock;
    import pi.core.Const;
    import pi.core.DateUtil;
    import pi.core.Ref;
    import pi.db.Database;
    import pi.security.Context;
    import pi.service.PolicyService;
    import pi.service.RatingService;

    /**
     * Quote-stage PolicyService: the transition table, createQuote, requote, submit, get, search.
     * Rating in 2012 for a Frame/Asphalt house built 1990, flood X, protection 5: multipliers 1100 x 1000 x 1000 x 1000 x 1000.
     * DWELLING premium at term 12 = limit x 4/1000 x 1100/1000. Risk score = 30 + round(100 / 20) = 35, Low.
     */
    public class PolicyTest extends TestCase {
        private var db:Database;
        private var csr:Context;
        private var reader:Context;
        private var prop:Number;

        override public function setUp():void {
            db = TestSupport.newDb();
            RatingService.seedDefaults(db);
            csr = TestSupport.ctxFor(db, Const.ROLE_CSR);
            reader = TestSupport.ctxFor(db, Const.ROLE_READONLY);
            prop = newProperty();
        }

        override public function tearDown():void {
            db.close();
            Clock.clear();
        }

        /** A customer (Ada Lovelace, Austin TX 73301) and one Frame/Asphalt house, flood zone X. Returns the property id. */
        private function newProperty():Number {
            var now:String = DateUtil.stamp();
            var cid:Number = db.insert("INSERT INTO customer (ref, cust_type, first_name, last_name, address1, city, state, zip, created_at, updated_at) " +
                "VALUES (:ref, 'Individual', 'Ada', 'Lovelace', '1 Test Way', 'Austin', 'TX', '73301', :t, :t)",
                {ref: Ref.next(db, Ref.CUSTOMER), t: now});
            return db.insert("INSERT INTO property (customer_id, address1, city, state, zip, construction, roof_type, year_built, sq_ft, flood_zone, replacement_cents, created_at, updated_at) " +
                "VALUES (:cid, '1 Test Way', 'Austin', 'TX', '73301', 'Frame', 'Asphalt', 1990, 1800, 'X', 30000000, :t, :t)",
                {cid: cid, t: now});
        }

        private function dwelling(limitCents:Number, deductibleCents:Number = 100000):Array {
            return [{code: Const.COV_DWELLING, limitCents: limitCents, deductibleCents: deductibleCents}];
        }

        private function statusOf(id:Number):String {
            return String(db.scalar("SELECT status FROM policy WHERE id = :id", {id: id}));
        }

        override public function register():void {
            add("canTransition allows exactly the 13 legal moves out of the 64 status pairs", function():void {
                var all:Array = [Const.POL_QUOTE, Const.POL_REFERRED, Const.POL_DECLINED, Const.POL_BOUND,
                    Const.POL_ACTIVE, Const.POL_CANCELLED, Const.POL_EXPIRED, Const.POL_RENEWED];
                var legal:Array = [
                    [Const.POL_QUOTE, Const.POL_REFERRED], [Const.POL_QUOTE, Const.POL_BOUND], [Const.POL_QUOTE, Const.POL_ACTIVE],
                    [Const.POL_REFERRED, Const.POL_QUOTE], [Const.POL_REFERRED, Const.POL_DECLINED],
                    [Const.POL_BOUND, Const.POL_ACTIVE], [Const.POL_BOUND, Const.POL_CANCELLED],
                    [Const.POL_ACTIVE, Const.POL_CANCELLED], [Const.POL_ACTIVE, Const.POL_EXPIRED], [Const.POL_ACTIVE, Const.POL_RENEWED],
                    [Const.POL_EXPIRED, Const.POL_RENEWED], [Const.POL_CANCELLED, Const.POL_ACTIVE], [Const.POL_CANCELLED, Const.POL_BOUND]
                ];
                var found:int = 0;
                for (var i:int = 0; i < all.length; i++) {
                    for (var j:int = 0; j < all.length; j++) {
                        var want:Boolean = false;
                        for (var k:int = 0; k < legal.length; k++) {
                            if (legal[k][0] == all[i] && legal[k][1] == all[j]) {
                                want = true;
                            }
                        }
                        assertEquals(want, PolicyService.canTransition(all[i], all[j]), all[i] + " to " + all[j]);
                        if (want) {
                            found++;
                        }
                    }
                }
                assertEquals(13, found);
            });

            add("createQuote stores a Quote with the rated premium, the term end and one coverage row", function():void {
                // DWELLING 30,000,000 x 4/1000 x 1100/1000 = 132,000 at term 12; expiration = 2012-03-15 + 12 months
                var id:Number = PolicyService.createQuote(csr, prop, "2012-03-15", 12, dwelling(30000000), "AG07");
                var row:Object = PolicyService.get(csr, id);
                assertEquals("Quote", String(row.status));
                assertEquals("POL-000001", String(row.policy_no));
                assertEquals("2013-03-15", String(row.expiration_date));
                assertEquals(132000, Number(row.premium_cents));
                assertEquals(100000, Number(row.deductible_cents));
                assertEquals(30000000, Number(row.tiv_cents));
                assertEquals(1, PolicyService.coverages(csr, id).length);
                assertEquals(1, TestSupport.auditCount(db, "policy.quote", "OK"));
            });

            add("createQuote accepts an effective date 90 days back and refuses 91", function():void {
                // 2012-03-15 minus 90 days = 2011-12-16; minus 91 days = 2011-12-15
                PolicyService.createQuote(csr, prop, "2011-12-16", 12, dwelling(30000000), "AG07");
                assertThrows(function():void {
                    PolicyService.createQuote(csr, prop, "2011-12-15", 12, dwelling(30000000), "AG07");
                }, AppError.VALIDATION);
            });

            add("worksheet rounds half-up at the cent: 113 cents of dwelling rates to 0, 114 to 1", function():void {
                // 113 x 4/1000 x 1100/1000 = 0.4972 -> 0 ; 114 -> 0.5016 -> 1
                var a:Number = PolicyService.createQuote(csr, prop, "2012-03-15", 12, dwelling(113, 0), "AG07");
                var b:Number = PolicyService.createQuote(csr, prop, "2012-03-15", 12, dwelling(114, 0), "AG07");
                assertEquals(0, Number(PolicyService.get(csr, a).premium_cents));
                assertEquals(1, Number(PolicyService.get(csr, b).premium_cents));
            });

            add("createQuote refuses bad input and an unknown property before writing anything", function():void {
                var dw:Array = dwelling(30000000);
                assertThrows(function():void { PolicyService.createQuote(csr, prop, "2012-03-15", 0, dw, "AG07"); }, AppError.VALIDATION);
                assertThrows(function():void { PolicyService.createQuote(csr, prop, "2012-03-15", 25, dw, "AG07"); }, AppError.VALIDATION);
                assertThrows(function():void { PolicyService.createQuote(csr, prop, "2012-02-30", 12, dw, "AG07"); }, AppError.VALIDATION);
                assertThrows(function():void { PolicyService.createQuote(csr, prop, "2012-03-15", 12, [], "AG07"); }, AppError.VALIDATION);
                assertThrows(function():void { PolicyService.createQuote(csr, prop, "2012-03-15", 12, [{code: Const.COV_CONTENTS, limitCents: 1000, deductibleCents: 0}], "AG07"); }, AppError.VALIDATION);
                assertThrows(function():void { PolicyService.createQuote(csr, prop, "2012-03-15", 12, dw.concat(dw), "AG07"); }, AppError.VALIDATION);
                assertThrows(function():void { PolicyService.createQuote(csr, prop, "2012-03-15", 12, dwelling(0), "AG07"); }, AppError.VALIDATION);
                assertThrows(function():void { PolicyService.createQuote(csr, prop, "2012-03-15", 12, dwelling(30000000, -1), "AG07"); }, AppError.VALIDATION);
                assertThrows(function():void { PolicyService.createQuote(csr, prop, "2012-03-15", 12, [{code: "BOGUS", limitCents: 1000}], "AG07"); }, AppError.VALIDATION);
                assertThrows(function():void { PolicyService.createQuote(csr, prop, "2012-03-15", 12, dw, "AGENT-CODE-IS-TOO-LONG"); }, AppError.VALIDATION);
                assertThrows(function():void { PolicyService.createQuote(csr, 999, "2012-03-15", 12, dw, "AG07"); }, AppError.NOT_FOUND);
                assertEquals(0, TestSupport.count(db, "policy"));
            });

            add("createQuote refuses a customer who is inactive", function():void {
                db.exec("UPDATE customer SET status = 'Inactive'");
                assertThrows(function():void { PolicyService.createQuote(csr, prop, "2012-03-15", 12, dwelling(30000000), "AG07"); }, AppError.VALIDATION);
                assertEquals(0, TestSupport.count(db, "policy"));
            });

            add("createQuote is denied to a read-only role, and the denial is audited", function():void {
                assertThrows(function():void { PolicyService.createQuote(reader, prop, "2012-03-15", 12, dwelling(30000000), "AG07"); }, AppError.DENIED);
                assertEquals(1, TestSupport.auditCount(db, "require", "DENIED"));
                assertEquals(0, TestSupport.count(db, "policy"));
            });

            add("a failure while storing coverages rolls back the policy row and gives the reference number back", function():void {
                db.failOnSql = "INSERT INTO coverage";
                assertThrows(function():void { PolicyService.createQuote(csr, prop, "2012-03-15", 12, dwelling(30000000), "AG07"); }, AppError.DB);
                assertEquals(0, TestSupport.count(db, "policy"));
                assertEquals(0, TestSupport.count(db, "coverage"));
                assertEquals(0, TestSupport.auditCount(db, "policy.quote", "OK"));
                var id:Number = PolicyService.createQuote(csr, prop, "2012-03-15", 12, dwelling(30000000), "AG07");
                assertEquals("POL-000001", String(PolicyService.get(csr, id).policy_no));
            });

            add("requote re-prices a Quote and replaces its coverage rows", function():void {
                var id:Number = PolicyService.createQuote(csr, prop, "2012-03-15", 12, dwelling(30000000), "AG07");
                // DWELLING 15,000,000 x 4/1000 x 1100/1000 = 66,000
                PolicyService.requote(csr, id, dwelling(15000000));
                assertEquals(66000, Number(PolicyService.get(csr, id).premium_cents));
                var covs:Array = PolicyService.coverages(csr, id);
                assertEquals(1, covs.length);
                assertEquals(66000, Number(covs[0].premium_cents));
                assertEquals(1, TestSupport.auditCount(db, "policy.requote", "OK"));
            });

            add("submit leaves a low-risk quote as a Quote with no referral", function():void {
                var id:Number = PolicyService.createQuote(csr, prop, "2012-03-15", 12, dwelling(30000000), "AG07");
                assertEquals("Quote", PolicyService.submit(csr, id));
                assertEquals(0, TestSupport.count(db, "referral"));
                assertEquals(1, TestSupport.auditCount(db, "policy.submit", "OK"));
            });

            add("submit of a high-TIV quote raises one Pending referral, and a second submit is refused", function():void {
                // DWELLING 150,000,000 is above the 100,000,000 TIV limit
                var id:Number = PolicyService.createQuote(csr, prop, "2012-03-15", 12, dwelling(150000000), "AG07");
                assertEquals("Referred", PolicyService.submit(csr, id));
                assertEquals("Referred", statusOf(id));
                var ref:Object = db.one("SELECT * FROM referral WHERE policy_id = :id", {id: id});
                assertEquals("Pending", String(ref.status));
                assertEquals(csr.username, String(ref.requested_by));
                assertTrue(String(ref.reason).indexOf("TIV 1,500,000.00 is above 1,000,000.00") == 0, String(ref.reason));
                assertEquals(1, TestSupport.auditCount(db, "policy.referral", "OK"));
                assertThrows(function():void { PolicyService.submit(csr, id); }, AppError.STATE);
                assertThrows(function():void { PolicyService.requote(csr, id, dwelling(10000000)); }, AppError.STATE);
                assertEquals(1, TestSupport.count(db, "referral"));
            });

            add("get and coverages report NOT_FOUND for a missing policy", function():void {
                assertThrows(function():void { PolicyService.get(reader, 999); }, AppError.NOT_FOUND);
                assertThrows(function():void { PolicyService.coverages(reader, 999); }, AppError.NOT_FOUND);
            });

            add("search matches policy number and name, filters by status, and treats % as literal text", function():void {
                PolicyService.createQuote(csr, prop, "2012-03-15", 12, dwelling(30000000), "AG07");
                assertEquals(1, PolicyService.search(reader, "POL-000001", "").length);
                assertEquals(1, PolicyService.search(reader, "  lovelace ", "").length);
                assertEquals(1, PolicyService.search(reader, "", "Quote").length);
                assertEquals(0, PolicyService.search(reader, "", "Active").length);
                assertEquals(0, PolicyService.search(reader, "%", "").length);
                assertThrows(function():void { PolicyService.search(reader, "", "Pending"); }, AppError.VALIDATION);
            });
        }
    }
}
