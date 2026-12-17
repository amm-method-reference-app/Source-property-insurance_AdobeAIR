package pi.test {
    import pi.core.AppError;
    import pi.core.Clock;
    import pi.core.Const;
    import pi.db.Database;
    import pi.security.Context;
    import pi.service.RatingService;

    /**
     * Rating factors, worksheet and risk score. Default factors are seeded in setUp (newDb() does not seed them).
     * "standard" property: Masonry 1000, Asphalt 1000, flood X 1000, protection 5 1000, built 1990 (age 22 on 2012-03-15, MID 1000).
     * Every multiplier is 1000, so its risk score is the base 30 (Low). Dwelling base rate is 4: premium = limit x 4 / 1000 x term / 12.
     */
    public class RatingTest extends TestCase {
        private var db:Database;
        private var uw:Context;

        override public function setUp():void {
            db = TestSupport.newDb();
            RatingService.seedDefaults(db);
            uw = TestSupport.ctxFor(db, Const.ROLE_UNDERWRITER);
        }

        override public function tearDown():void {
            db.close();
            Clock.clear();
        }

        private function standard():Object {
            return {construction: "Masonry", roof_type: "Asphalt", year_built: 1990, flood_zone: "X", protection_class: 5};
        }

        private function cov(code:String, limitCents:Number, deductibleCents:Number = 0):Object {
            return {code: code, limitCents: limitCents, deductibleCents: deductibleCents};
        }

        private function dwellingPremium(limitCents:Number, term:int, property:Object = null):Number {
            var p:Object = property == null ? standard() : property;
            return RatingService.worksheet(db, p, [cov(Const.COV_DWELLING, limitCents)], term).premiumCents;
        }

        override public function register():void {
            add("seedDefaults inserts 32 factor rows and a second call keeps edited values", function():void {
                // 7 BASE + 4 CONSTRUCTION + 5 ROOF + 3 FLOOD_ZONE + 3 AGE + 10 PROTECTION = 32
                assertEquals(32, TestSupport.count(db, "rating_factor"));
                RatingService.setFactor(uw, "BASE", "DWELLING", 5);
                RatingService.seedDefaults(db);
                assertEquals(32, TestSupport.count(db, "rating_factor"));
                assertEquals(5, RatingService.factorPermille(db, "BASE", Const.COV_DWELLING));
            });

            add("worksheet prices each coverage at its base rate and totals the rounded premiums", function():void {
                // DWELLING 30,000,000 x 4/1000 = 120,000; CONTENTS 1,500,000 x 3/1000 = 4,500; LIABILITY 10,000,000 x 1/1000 = 10,000
                // total 134,500; TIV = 30,000,000 + 1,500,000 = 31,500,000; deductible = largest = 100,000; score 30 Low
                var ws:Object = RatingService.worksheet(db, standard(), [cov(Const.COV_DWELLING, 30000000, 100000),
                    cov(Const.COV_CONTENTS, 1500000, 50000), cov(Const.COV_LIABILITY, 10000000)], 12);
                assertEquals(120000, ws.coverages[0].premiumCents);
                assertEquals(4500, ws.coverages[1].premiumCents);
                assertEquals(10000, ws.coverages[2].premiumCents);
                assertEquals(134500, ws.premiumCents);
                assertEquals(31500000, ws.tivCents);
                assertEquals(100000, ws.deductibleCents);
                assertEquals(30, ws.riskScore);
                assertEquals(Const.TIER_LOW, ws.riskTier);
            });

            add("term scales the premium by term over 12", function():void {
                // 120,000 x 1/12 = 10,000 exactly; 120,000 x 6/12 = 60,000
                assertEquals(10000, dwellingPremium(30000000, 1));
                assertEquals(60000, dwellingPremium(30000000, 6));
            });

            add("half-up rounding at the coverage level", function():void {
                // 1,500 x 4/1000 x 1/12 = 0.5 -> 1 (half-up); 1,499 gives 0.49967 -> 0
                assertEquals(1, dwellingPremium(1500, 1));
                assertEquals(0, dwellingPremium(1499, 1));
            });

            add("multipliers stack and the coverage premium rounds half-up once", function():void {
                // Frame 1100, Wood 1200, flood A 1400, protection 9 1300, built 1900 (age 112, OLD 1150)
                // product of multipliers = 2.76276; premium = 30,000,000 x 4/1000 x 2.76276 = 331,531.2 -> 331,531
                // score: excess 100 + 200 + 400 + 300 + 150 = 1150; 1150/20 = 57.5 -> 58; 30 + 58 = 88 High
                var p:Object = {construction: "Frame", roof_type: "Wood", year_built: 1900, flood_zone: "A", protection_class: 9};
                var ws:Object = RatingService.worksheet(db, p, [cov(Const.COV_DWELLING, 30000000)], 12);
                assertEquals(331531, ws.premiumCents);
                assertEquals(88, ws.riskScore);
                assertEquals(Const.TIER_HIGH, ws.riskTier);
            });

            add("building age bands: 20 years is NEW (950), 21 years is MID (1000)", function():void {
                // built 1992 = age 20 -> NEW: 120,000 x 0.950 = 114,000; built 1991 = age 21 -> MID: 120,000
                var newer:Object = {construction: "Masonry", roof_type: "Asphalt", year_built: 1992, flood_zone: "X", protection_class: 5};
                var older:Object = {construction: "Masonry", roof_type: "Asphalt", year_built: 1991, flood_zone: "X", protection_class: 5};
                assertEquals(114000, dwellingPremium(30000000, 12, newer));
                assertEquals(120000, dwellingPremium(30000000, 12, older));
            });

            add("a coverage without a base rate is refused rather than priced at 100 percent", function():void {
                db.exec("DELETE FROM rating_factor WHERE factor_type = 'BASE' AND factor_key = 'FLOOD'");
                assertThrows(function():void {
                    RatingService.worksheet(db, standard(), [cov(Const.COV_FLOOD, 1000000)], 12);
                }, AppError.STATE);
            });

            add("a missing multiplier row counts as neutral 1000", function():void {
                // Frame is 1100 when seeded: 120,000 x 1.1 = 132,000. With its row removed the premium is the Masonry one, 120,000.
                db.exec("DELETE FROM rating_factor WHERE factor_type = 'CONSTRUCTION' AND factor_key = 'Frame'");
                var frame:Object = {construction: "Frame", roof_type: "Asphalt", year_built: 1990, flood_zone: "X", protection_class: 5};
                assertEquals(120000, dwellingPremium(30000000, 12, frame));
            });

            add("worksheet input is validated", function():void {
                assertThrows(function():void { RatingService.worksheet(db, standard(), [], 12); }, AppError.VALIDATION);
                assertThrows(function():void {
                    RatingService.worksheet(db, standard(), [cov(Const.COV_DWELLING, 1000), cov(Const.COV_DWELLING, 1000)], 12);
                }, AppError.VALIDATION);
                assertThrows(function():void { RatingService.worksheet(db, standard(), [cov(Const.COV_DWELLING, 0)], 12); }, AppError.VALIDATION);
                assertThrows(function():void { RatingService.worksheet(db, standard(), [cov("BOGUS", 1000)], 12); }, AppError.VALIDATION);
                assertThrows(function():void { RatingService.worksheet(db, standard(), [cov(Const.COV_DWELLING, 1000)], 25); }, AppError.VALIDATION);
            });

            add("riskScore is clamped to 100", function():void {
                // Frame +100, Wood +200, flood V +800, protection 10 +300, built 1900 OLD +150: excess 1550
                // 30 + round(1550 / 20 = 77.5) = 30 + 78 = 108, clamped to 100
                var p:Object = {construction: "Frame", roof_type: "Wood", year_built: 1900, flood_zone: "V", protection_class: 10};
                assertEquals(100, RatingService.riskScore(db, p));
            });

            add("riskTier cuts at 40 and 70", function():void {
                assertEquals(Const.TIER_LOW, RatingService.riskTier(39));
                assertEquals(Const.TIER_MEDIUM, RatingService.riskTier(40));
                assertEquals(Const.TIER_MEDIUM, RatingService.riskTier(69));
                assertEquals(Const.TIER_HIGH, RatingService.riskTier(70));
            });

            add("setFactor changes the premium and writes one audit row", function():void {
                RatingService.setFactor(uw, "BASE", "DWELLING", 5);
                // 30,000,000 x 5/1000 = 150,000
                assertEquals(150000, dwellingPremium(30000000, 12));
                assertEquals(1, TestSupport.auditCount(db, "rating.setFactor", "OK"));
            });

            add("setFactor refuses unknown keys and out-of-range permille", function():void {
                assertThrows(function():void { RatingService.setFactor(uw, "BASE", "NOPE", 5); }, AppError.VALIDATION);
                assertThrows(function():void { RatingService.setFactor(uw, "BASE", "DWELLING", 0); }, AppError.VALIDATION);
                assertThrows(function():void { RatingService.setFactor(uw, "BASE", "DWELLING", 5001); }, AppError.VALIDATION);
                assertEquals(4, RatingService.factorPermille(db, "BASE", Const.COV_DWELLING));
            });

            add("a role without rating.admin cannot change a factor and the denial is audited", function():void {
                var adjuster:Context = TestSupport.ctxFor(db, Const.ROLE_ADJUSTER);
                assertThrows(function():void { RatingService.setFactor(adjuster, "BASE", "DWELLING", 5); }, AppError.DENIED);
                assertEquals(1, TestSupport.auditCount(db, "require", "DENIED"));
                assertEquals(4, RatingService.factorPermille(db, "BASE", Const.COV_DWELLING));
            });

            add("setFactor refreshes the stored risk of existing properties", function():void {
                // BillingFixture property: Frame, Asphalt, built 1990, flood X, protection 5 (stored score starts at 0)
                var policy:Number = BillingFixture.policy(db, 100000);
                var pid:Number = Number(db.scalar("SELECT property_id FROM policy WHERE id = :id", {id: policy}));
                RatingService.setFactor(uw, "CONSTRUCTION", "Frame", 1500);
                // excess 500; 500/20 = 25; score 55, Medium
                var row:Object = db.one("SELECT risk_score, risk_tier FROM property WHERE id = :id", {id: pid});
                assertEquals(55, Number(row.risk_score));
                assertEquals(Const.TIER_MEDIUM, String(row.risk_tier));
            });

            add("a failed audit write rolls the factor change back", function():void {
                db.failOnSql = "INSERT INTO audit_log";
                assertThrows(function():void { RatingService.setFactor(uw, "BASE", "DWELLING", 5); }, AppError.DB);
                assertEquals(4, RatingService.factorPermille(db, "BASE", Const.COV_DWELLING));
            });

            add("factors lists every row for a read-only role", function():void {
                var reader:Context = TestSupport.ctxFor(db, Const.ROLE_READONLY);
                assertEquals(32, RatingService.factors(reader).length);
            });
        }
    }
}
