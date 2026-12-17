package pi.test {
    import pi.core.AppError;
    import pi.core.Clock;
    import pi.core.Config;
    import pi.core.Const;
    import pi.core.DateUtil;
    import pi.core.Ref;
    import pi.db.Database;
    import pi.security.Context;
    import pi.service.PolicyService;
    import pi.service.RatingService;
    import pi.service.UnderwritingService;

    /**
     * Referral rules, referral decisions and moratoria. Today is 2012-03-15.
     * Risk score = 30 + round(sum of (multiplier - 1000) / 20). For Frame (1100) / Asphalt (1000) / built 1990 = MID (1000):
     *   flood X (1000), protection 5 (1000): excess 100, score 35.
     *   flood A (1400), protection 10 (1300): excess 100 + 400 + 300 = 800, score 30 + 40 = 70, exactly the default limit.
     *   flood V (1800), protection 5: excess 100 + 800 = 900, score 30 + 45 = 75.
     */
    public class UnderwritingTest extends TestCase {
        private var db:Database;
        private var admin:Context;
        private var csr:Context;
        private var uw:Context;
        private var manager:Context;
        private var reader:Context;

        override public function setUp():void {
            db = TestSupport.newDb();
            RatingService.seedDefaults(db);
            admin = TestSupport.adminCtx(db);
            csr = TestSupport.ctxFor(db, Const.ROLE_CSR);
            uw = TestSupport.ctxFor(db, Const.ROLE_UNDERWRITER);
            manager = TestSupport.ctxFor(db, Const.ROLE_MANAGER);
            reader = TestSupport.ctxFor(db, Const.ROLE_READONLY);
        }

        override public function tearDown():void {
            db.close();
            Clock.clear();
        }

        private function newProperty(flood:String = "X", protection:int = 5, state:String = "TX", zip:String = "73301"):Number {
            var now:String = DateUtil.stamp();
            var cid:Number = db.insert("INSERT INTO customer (ref, cust_type, first_name, last_name, address1, city, state, zip, created_at, updated_at) " +
                "VALUES (:ref, 'Individual', 'Ada', 'Lovelace', '1 Test Way', 'Austin', :state, :zip, :t, :t2)",
                {ref: Ref.next(db, Ref.CUSTOMER), state: state, zip: zip, t: now, t2: now});
            return db.insert("INSERT INTO property (customer_id, address1, city, state, zip, construction, roof_type, year_built, sq_ft, flood_zone, protection_class, replacement_cents, created_at, updated_at) " +
                "VALUES (:cid, '1 Test Way', 'Austin', :state, :zip, 'Frame', 'Asphalt', 1990, 1800, :flood, :pc, 30000000, :t, :t2)",
                {cid: cid, state: state, zip: zip, flood: flood, pc: protection, t: now, t2: now});
        }

        private function propRow(id:Number):Object {
            return db.one("SELECT * FROM property WHERE id = :id", {id: id});
        }

        private function reasonFor(tivCents:Number, propertyId:Number):String {
            return UnderwritingService.needsReferral(db, {tiv_cents: tivCents}, propRow(propertyId));
        }

        private function quote(limitCents:Number, ctx:Context = null):Number {
            return PolicyService.createQuote(ctx == null ? admin : ctx, newProperty(), "2012-03-15", 12,
                [{code: Const.COV_DWELLING, limitCents: limitCents, deductibleCents: 100000}], "AG07");
        }

        /** A Referred policy (TIV 1,500,000.00) submitted by `by`. Returns the referral id. */
        private function referred(by:Context):Number {
            var id:Number = quote(150000000, by);
            PolicyService.submit(by, id);
            return Number(db.scalar("SELECT id FROM referral WHERE policy_id = :id", {id: id}));
        }

        private function policyOf(referralId:Number):Number {
            return Number(db.scalar("SELECT policy_id FROM referral WHERE id = :id", {id: referralId}));
        }

        private function statusOf(policyId:Number):String {
            return String(db.scalar("SELECT status FROM policy WHERE id = :id", {id: policyId}));
        }

        private function referralStatus(id:Number):String {
            return String(db.scalar("SELECT status FROM referral WHERE id = :id", {id: id}));
        }

        private function rep(ch:String, n:int):String {
            var s:String = "";
            for (var i:int = 0; i < n; i++) {
                s += ch;
            }
            return s;
        }

        private function addTx(zip:String = "733", start:String = "2012-03-01", end:String = "2012-03-31"):Number {
            return UnderwritingService.addMoratorium(admin, "tx", zip, "Wind", start, end, "Storm season");
        }

        override public function register():void {
            add("TIV of exactly 1,000,000.00 needs no referral and one cent more does", function():void {
                var p:Number = newProperty();
                assertNull(reasonFor(100000000, p));
                assertEquals("TIV 1,000,000.01 is above 1,000,000.00", reasonFor(100000001, p));
            });

            add("the risk score threshold is inclusive: 35 refers when the limit is 35 and not when it is 36", function():void {
                var p:Number = newProperty();
                assertNull(reasonFor(1000, p));
                Config.set(db, Config.REFERRAL_RISK, "36");
                assertNull(reasonFor(1000, p));
                Config.set(db, Config.REFERRAL_RISK, "35");
                assertEquals("risk score 35 is at or above 35", reasonFor(1000, p));
            });

            add("a score of exactly 70 refers under the default limit even without flood zone V", function():void {
                assertEquals("risk score 70 is at or above 70", reasonFor(1000, newProperty("A", 10)));
            });

            add("flood zone V adds its own reason, and all reasons are joined with a semicolon in rule order", function():void {
                var v:Number = newProperty("V");
                assertEquals("risk score 75 is at or above 70; flood zone V", reasonFor(1000, v));
                assertEquals("TIV 1,500,000.00 is above 1,000,000.00; risk score 75 is at or above 70; flood zone V", reasonFor(150000000, v));
            });

            add("a raised TIV limit from Config is honoured", function():void {
                Config.set(db, Config.REFERRAL_TIV_CENTS, "200000000");
                assertNull(reasonFor(150000000, newProperty()));
            });

            add("moratorium matches state, ZIP prefix and the inclusive date range only", function():void {
                addTx();
                assertNotNull(UnderwritingService.moratoriumApplies(db, "TX", "73301", "2012-03-15"));
                assertNotNull(UnderwritingService.moratoriumApplies(db, "TX", "73301", "2012-03-01"));
                assertNotNull(UnderwritingService.moratoriumApplies(db, "TX", "73301", "2012-03-31"));
                assertNull(UnderwritingService.moratoriumApplies(db, "TX", "73301", "2012-02-29"));
                assertNull(UnderwritingService.moratoriumApplies(db, "TX", "73301", "2012-04-01"));
                assertNull(UnderwritingService.moratoriumApplies(db, "TX", "73401", "2012-03-15"));
                assertNull(UnderwritingService.moratoriumApplies(db, "FL", "73301", "2012-03-15"));
            });

            add("a blank ZIP prefix covers the whole state, and an inactive moratorium covers nothing", function():void {
                var id:Number = UnderwritingService.addMoratorium(admin, "fl", "", "Wind", "2012-03-01", "2012-03-31", "");
                assertNotNull(UnderwritingService.moratoriumApplies(db, "FL", "33101", "2012-03-15"));
                assertNull(db.scalar("SELECT zip_prefix FROM moratorium WHERE id = :id", {id: id}));
                assertNull(db.scalar("SELECT note FROM moratorium WHERE id = :id", {id: id}));
                UnderwritingService.setMoratoriumActive(admin, id, false);
                assertNull(UnderwritingService.moratoriumApplies(db, "FL", "33101", "2012-03-15"));
            });

            add("addMoratorium stores an upper-case state, an active row and one audit row; a one-day range is valid", function():void {
                var id:Number = addTx("733", "2012-03-15", "2012-03-15");
                var row:Object = db.one("SELECT * FROM moratorium WHERE id = :id", {id: id});
                assertEquals("TX", String(row.state));
                assertEquals("733", String(row.zip_prefix));
                assertEquals(1, int(row.active));
                assertEquals(1, TestSupport.auditCount(db, "moratorium.add", "OK"));
            });

            add("addMoratorium refuses bad state, ZIP, peril, dates and note, and writes nothing", function():void {
                assertThrows(function():void { UnderwritingService.addMoratorium(uw, "ZZ", "733", "Wind", "2012-03-01", "2012-03-31", ""); }, AppError.VALIDATION);
                assertThrows(function():void { UnderwritingService.addMoratorium(uw, "TX", "ABC", "Wind", "2012-03-01", "2012-03-31", ""); }, AppError.VALIDATION);
                assertThrows(function():void { UnderwritingService.addMoratorium(uw, "TX", "733012", "Wind", "2012-03-01", "2012-03-31", ""); }, AppError.VALIDATION);
                assertThrows(function():void { UnderwritingService.addMoratorium(uw, "TX", "733", "  ", "2012-03-01", "2012-03-31", ""); }, AppError.VALIDATION);
                assertThrows(function():void { UnderwritingService.addMoratorium(uw, "TX", "733", rep("P", 41), "2012-03-01", "2012-03-31", ""); }, AppError.VALIDATION);
                assertThrows(function():void { UnderwritingService.addMoratorium(uw, "TX", "733", "Wind", "2012-03-31", "2012-03-01", ""); }, AppError.VALIDATION);
                assertThrows(function():void { UnderwritingService.addMoratorium(uw, "TX", "733", "Wind", "2012-02-30", "2012-03-01", ""); }, AppError.VALIDATION);
                assertThrows(function():void { UnderwritingService.addMoratorium(uw, "TX", "733", "Wind", "2012-03-01", "2012-03-31", rep("n", 501)); }, AppError.VALIDATION);
                assertEquals(0, TestSupport.count(db, "moratorium"));
                UnderwritingService.addMoratorium(uw, "TX", "733", rep("P", 40), "2012-03-01", "2012-03-31", rep("n", 500));
                assertEquals(1, TestSupport.count(db, "moratorium"));
            });

            add("moratorium changes need rating.admin: CSR, Manager and ReadOnly are denied and each denial is audited", function():void {
                var id:Number = addTx();
                assertThrows(function():void { UnderwritingService.addMoratorium(csr, "TX", "733", "Wind", "2012-03-01", "2012-03-31", ""); }, AppError.DENIED);
                assertThrows(function():void { UnderwritingService.addMoratorium(manager, "TX", "733", "Wind", "2012-03-01", "2012-03-31", ""); }, AppError.DENIED);
                assertThrows(function():void { UnderwritingService.setMoratoriumActive(reader, id, false); }, AppError.DENIED);
                assertEquals(3, TestSupport.auditCount(db, "require", "DENIED"));
                assertEquals(1, TestSupport.count(db, "moratorium"));
                assertEquals(1, int(db.scalar("SELECT active FROM moratorium WHERE id = :id", {id: id})));
            });

            add("a failure while auditing addMoratorium rolls the row back", function():void {
                db.failOnSql = "INSERT INTO audit_log";
                assertThrows(function():void { addTx(); }, AppError.DB);
                assertEquals(0, TestSupport.count(db, "moratorium"));
            });

            add("setMoratoriumActive switches a row off and on, audits each change and refuses an unknown id", function():void {
                var id:Number = addTx();
                UnderwritingService.setMoratoriumActive(uw, id, false);
                assertEquals(0, int(db.scalar("SELECT active FROM moratorium WHERE id = :id", {id: id})));
                UnderwritingService.setMoratoriumActive(uw, id, true);
                assertEquals(1, int(db.scalar("SELECT active FROM moratorium WHERE id = :id", {id: id})));
                assertEquals(1, TestSupport.auditCount(db, "moratorium.deactivate", "OK"));
                assertEquals(1, TestSupport.auditCount(db, "moratorium.activate", "OK"));
                assertThrows(function():void { UnderwritingService.setMoratoriumActive(uw, 999, true); }, AppError.NOT_FOUND);
                assertThrows(function():void { UnderwritingService.setMoratoriumActive(uw, 0, true); }, AppError.VALIDATION);
            });

            add("moratoria lists active rows first, and any role that can read policies may list them", function():void {
                var first:Number = addTx();
                var second:Number = addTx("734");
                UnderwritingService.setMoratoriumActive(admin, first, false);
                var list:Array = UnderwritingService.moratoria(reader);
                assertEquals(2, list.length);
                assertEquals(second, Number(list[0].id));
                assertEquals(first, Number(list[1].id));
            });

            add("decide approve returns the policy to Quote and records who decided, when and why", function():void {
                var ref:Number = referred(csr);
                UnderwritingService.decide(manager, ref, true, "  Reviewed the survey  ");
                var row:Object = db.one("SELECT * FROM referral WHERE id = :id", {id: ref});
                assertEquals("Approved", String(row.status));
                assertEquals(manager.username, String(row.decided_by));
                assertEquals("Reviewed the survey", String(row.decision_note));
                assertEquals("2012-03-15 12:00:00", String(row.decided_at));
                assertEquals("Quote", statusOf(policyOf(ref)));
                assertEquals(1, TestSupport.auditCount(db, "referral.approve", "OK"));
            });

            add("an approval needs no note, and the stored note is then NULL", function():void {
                var ref:Number = referred(csr);
                UnderwritingService.decide(manager, ref, true, "");
                assertNull(db.scalar("SELECT decision_note FROM referral WHERE id = :id", {id: ref}));
            });

            add("decide decline makes the policy Declined and needs a note", function():void {
                var ref:Number = referred(csr);
                assertThrows(function():void { UnderwritingService.decide(manager, ref, false, ""); }, AppError.VALIDATION);
                assertThrows(function():void { UnderwritingService.decide(manager, ref, false, "   "); }, AppError.VALIDATION);
                assertEquals("Pending", referralStatus(ref));
                assertEquals("Referred", statusOf(policyOf(ref)));
                UnderwritingService.decide(manager, ref, false, "Outside appetite");
                assertEquals("Declined", referralStatus(ref));
                assertEquals("Declined", statusOf(policyOf(ref)));
                assertEquals(1, TestSupport.auditCount(db, "referral.decline", "OK"));
            });

            add("a note of 500 characters is kept and 501 is refused", function():void {
                var ref:Number = referred(csr);
                assertThrows(function():void { UnderwritingService.decide(manager, ref, true, rep("n", 501)); }, AppError.VALIDATION);
                UnderwritingService.decide(manager, ref, true, rep("n", 500));
                assertEquals(500, String(db.scalar("SELECT decision_note FROM referral WHERE id = :id", {id: ref})).length);
            });

            add("decide refuses the requester, a second decision, an unknown id and a bad id", function():void {
                var own:Number = referred(uw);
                assertThrows(function():void { UnderwritingService.decide(uw, own, true, "ok"); }, AppError.VALIDATION);
                assertEquals("Pending", referralStatus(own));
                UnderwritingService.decide(manager, own, true, "ok");
                assertThrows(function():void { UnderwritingService.decide(manager, own, false, "changed my mind"); }, AppError.STATE);
                assertEquals("Approved", referralStatus(own));
                assertThrows(function():void { UnderwritingService.decide(manager, 999, true, ""); }, AppError.NOT_FOUND);
                assertThrows(function():void { UnderwritingService.decide(manager, 0, true, ""); }, AppError.VALIDATION);
            });

            add("decide is denied to CSR and ReadOnly, and the denial is audited", function():void {
                var ref:Number = referred(csr);
                assertThrows(function():void { UnderwritingService.decide(csr, ref, true, ""); }, AppError.DENIED);
                assertThrows(function():void { UnderwritingService.decide(reader, ref, true, ""); }, AppError.DENIED);
                assertEquals(2, TestSupport.auditCount(db, "require", "DENIED"));
                assertEquals("Pending", referralStatus(ref));
            });

            add("decide refuses when the policy is no longer Referred and leaves the referral Pending", function():void {
                var ref:Number = referred(csr);
                db.exec("UPDATE policy SET status = 'Quote' WHERE id = :id", {id: policyOf(ref)});
                assertThrows(function():void { UnderwritingService.decide(manager, ref, true, ""); }, AppError.STATE);
                assertEquals("Pending", referralStatus(ref));
            });

            add("a failure while updating the referral rolls the policy status change back", function():void {
                var ref:Number = referred(csr);
                db.failOnSql = "UPDATE referral SET status";
                assertThrows(function():void { UnderwritingService.decide(manager, ref, true, "ok"); }, AppError.DB);
                assertEquals("Referred", statusOf(policyOf(ref)));
                assertEquals("Pending", referralStatus(ref));
                assertEquals(0, TestSupport.auditCount(db, "referral.approve", "OK"));
            });

            add("referrals lists newest first with policy number and customer name, and filters by status", function():void {
                var a:Number = referred(csr);
                var b:Number = referred(csr);
                UnderwritingService.decide(manager, a, true, "");
                var all:Array = UnderwritingService.referrals(reader, "");
                assertEquals(2, all.length);
                assertEquals(b, Number(all[0].id));
                assertEquals("Ada Lovelace", String(all[0].customer_name));
                assertEquals("POL-000002", String(all[0].policy_no));
                assertEquals(1, UnderwritingService.referrals(reader, "Pending").length);
                assertEquals(1, UnderwritingService.referrals(reader, "Approved").length);
                assertEquals(0, UnderwritingService.referrals(reader, "Declined").length);
                assertThrows(function():void { UnderwritingService.referrals(reader, "Open"); }, AppError.VALIDATION);
            });

            add("after an approval, submit does not ask again and a requote that still needs referral raises a new one", function():void {
                var ref:Number = referred(csr);
                var id:Number = policyOf(ref);
                UnderwritingService.decide(manager, ref, true, "ok");
                assertEquals("Quote", PolicyService.submit(csr, id));
                assertEquals(1, TestSupport.count(db, "referral"));
                // a lower TIV keeps the approval; a TIV that is still above the limit needs a fresh decision
                PolicyService.requote(csr, id, [{code: Const.COV_DWELLING, limitCents: 20000000, deductibleCents: 100000}]);
                assertEquals("Quote", statusOf(id));
                PolicyService.requote(csr, id, [{code: Const.COV_DWELLING, limitCents: 160000000, deductibleCents: 100000}]);
                assertEquals("Referred", statusOf(id));
                assertEquals(2, TestSupport.count(db, "referral"));
                assertEquals("Pending", String(db.scalar("SELECT status FROM referral ORDER BY id DESC LIMIT 1")));
            });
        }
    }
}
