package pi.service {
    import pi.core.AppError;
    import pi.core.Audit;
    import pi.core.Const;
    import pi.core.DateUtil;
    import pi.core.Validate;
    import pi.db.Database;
    import pi.security.Context;
    import pi.security.Permission;

    /**
     * Rating factors, risk score and the premium worksheet. Every public method is static.
     *
     * Premium per coverage, exact integer arithmetic, rounded half-up once:
     *   premium = round( limit x base/1000 x construction/1000 x roof/1000 x flood/1000 x protection/1000 x age/1000 x term/12 )
     * base is the coverage's BASE factor (permille of limit). A missing BASE row is refused with STATE, because pricing it
     * at 1000 would charge 100% of the limit. The five multipliers are read from rating_factor (1000 = 1.000; a missing
     * one counts as 1000). The worksheet total is the sum of the rounded coverage premiums.
     * The product exceeds 2^53, so it is carried in base-1000 digit arrays instead of Number.
     *
     * TIV = DWELLING + OTHER_STRUCT + CONTENTS limits. LIABILITY, LOSS_OF_USE, FLOOD and WIND_HAIL are not values at risk.
     * Deductible = the largest coverage deductible.
     *
     * Risk score = clamp(30 + round( sum over construction, roof, flood zone, protection, age of (multiplier - 1000) / 20 ), 0, 100).
     * Tiers: below 40 Low; 40 to 69 Medium; 70 and above High.
     * Age in years = current year - year_built: 20 or less NEW, 21 to 50 MID, more than 50 OLD.
     */
    public class RatingService {
        private static const TIV_CODES:Array = [Const.COV_DWELLING, Const.COV_OTHER_STRUCT, Const.COV_CONTENTS];
        private static const SCORE_BASE:int = 30;
        private static const SCORE_DIVISOR:int = 20;
        private static const AGE_NEW_MAX:int = 20;
        private static const AGE_MID_MAX:int = 50;

        /** Default rating_factor rows as [factor_type, factor_key, permille]. Also the list of keys setFactor accepts. */
        private static function defaultFactors():Array {
            var rows:Array = [
                ["BASE", Const.COV_DWELLING, 4], ["BASE", Const.COV_OTHER_STRUCT, 2], ["BASE", Const.COV_CONTENTS, 3],
                ["BASE", Const.COV_LIABILITY, 1], ["BASE", Const.COV_LOSS_OF_USE, 1], ["BASE", Const.COV_FLOOD, 2],
                ["BASE", Const.COV_WIND_HAIL, 3],
                ["CONSTRUCTION", "Frame", 1100], ["CONSTRUCTION", "Masonry", 1000], ["CONSTRUCTION", "Concrete", 950],
                ["CONSTRUCTION", "Steel", 900],
                ["ROOF", "Asphalt", 1000], ["ROOF", "Tile", 950], ["ROOF", "Metal", 900], ["ROOF", "Wood", 1200], ["ROOF", "Flat", 1050],
                ["FLOOD_ZONE", "X", 1000], ["FLOOD_ZONE", "A", 1400], ["FLOOD_ZONE", "V", 1800],
                ["AGE", "NEW", 950], ["AGE", "MID", 1000], ["AGE", "OLD", 1150]
            ];
            for (var c:int = 1; c <= 10; c++) {
                rows.push(["PROTECTION", String(c), c <= 3 ? 900 : (c <= 6 ? 1000 : (c <= 8 ? 1100 : 1300))]);
            }
            return rows;
        }

        /** Inserts the default factors that are missing. Idempotent; the UNIQUE(factor_type, factor_key) constraint does the matching. */
        public static function seedDefaults(db:Database):void {
            var rows:Array = defaultFactors();
            var now:String = DateUtil.stamp();
            db.tx(function():void {
                for (var i:int = 0; i < rows.length; i++) {
                    db.exec("INSERT OR IGNORE INTO rating_factor (factor_type, factor_key, permille, updated_at) VALUES (:t, :k, :p, :u)",
                        {t: rows[i][0], k: rows[i][1], p: rows[i][2], u: now});
                }
            });
        }

        /** Stored permille for a factor, or 1000 (neutral) when no row exists. */
        public static function factorPermille(db:Database, factorType:String, key:String):int {
            var v:* = db.scalar("SELECT permille FROM rating_factor WHERE factor_type = :t AND factor_key = :k", {t: factorType, k: key});
            return v == null ? 1000 : int(v);
        }

        /** 0..100. Property keys: construction, roof_type, year_built, flood_zone, protection_class (column names). */
        public static function riskScore(db:Database, property:Object):int {
            return scoreOf(multipliers(db, property));
        }

        public static function riskTier(score:int):String {
            if (score < 40) {
                return Const.TIER_LOW;
            }
            return score < 70 ? Const.TIER_MEDIUM : Const.TIER_HIGH;
        }

        /** Prices the coverages for a term. See the class header for the formula. Takes db, so it needs no session (as the contract states). */
        public static function worksheet(db:Database, property:Object, coverages:Array, termMonths:int):Object {
            var term:int = Validate.intRange(termMonths, 1, 24, "Term");
            var list:Array = validCoverages(coverages);
            var m:Array = multipliers(db, property);
            var out:Array = [];
            var total:Number = 0;
            var tiv:Number = 0;
            var deductible:Number = 0;
            for (var i:int = 0; i < list.length; i++) {
                var c:Object = list[i];
                var premium:Number = coveragePremium(c.limitCents, baseRate(db, c.code), m, term);
                out.push({code: c.code, limitCents: c.limitCents, deductibleCents: c.deductibleCents, premiumCents: premium});
                total += premium;
                if (TIV_CODES.indexOf(c.code) >= 0) {
                    tiv += c.limitCents;
                }
                if (c.deductibleCents > deductible) {
                    deductible = c.deductibleCents;
                }
            }
            var score:int = scoreOf(m);
            return {coverages: out, premiumCents: total, tivCents: tiv, deductibleCents: deductible,
                riskScore: score, riskTier: riskTier(score)};
        }

        /** Every factor row, for the underwriting screen. */
        public static function factors(ctx:Context):Array {
            ctx.require(Permission.POLICY_READ);
            return ctx.db.query("SELECT factor_type, factor_key, permille, updated_at FROM rating_factor ORDER BY factor_type, factor_key");
        }

        /** Upserts one factor. Only keys from defaultFactors() are accepted, so a typo cannot create a factor nothing reads. */
        public static function setFactor(ctx:Context, factorType:String, key:String, permille:int):void {
            ctx.require(Permission.RATING_ADMIN);
            var type:String = String(factorType);
            var k:String = String(key);
            if (!isKnown(type, k)) {
                throw AppError.validation("Unknown rating factor: " + type + " / " + k + ".");
            }
            var value:int = Validate.intRange(permille, 1, 5000, "Permille");
            ctx.db.tx(function():void {
                var old:* = ctx.db.scalar("SELECT permille FROM rating_factor WHERE factor_type = :t AND factor_key = :k", {t: type, k: k});
                var changed:int = ctx.db.exec("UPDATE rating_factor SET permille = :p, updated_at = :u WHERE factor_type = :t AND factor_key = :k",
                    {p: value, u: DateUtil.stamp(), t: type, k: k});
                if (changed == 0) {
                    ctx.db.exec("INSERT INTO rating_factor (factor_type, factor_key, permille, updated_at) VALUES (:t, :k, :p, :u)",
                        {t: type, k: k, p: value, u: DateUtil.stamp()});
                }
                refreshRiskScores(ctx.db);
                ctx.audit("rating_factor", type + ":" + k, "rating.setFactor", Audit.OK,
                    (old == null ? "default" : String(old)) + " -> " + value);
            });
        }

        /** Stored property risk is a cache of riskScore; a factor change must not leave it stale. */
        private static function refreshRiskScores(db:Database):void {
            var rows:Array = db.query("SELECT id, construction, roof_type, year_built, flood_zone, protection_class FROM property");
            for (var i:int = 0; i < rows.length; i++) {
                var score:int = riskScore(db, rows[i]);
                db.exec("UPDATE property SET risk_score = :s, risk_tier = :t WHERE id = :id",
                    {s: score, t: riskTier(score), id: rows[i].id});
            }
        }

        private static function isKnown(type:String, key:String):Boolean {
            var rows:Array = defaultFactors();
            for (var i:int = 0; i < rows.length; i++) {
                if (rows[i][0] == type && rows[i][1] == key) {
                    return true;
                }
            }
            return false;
        }

        /** Strict: a coverage without a BASE row cannot be priced, so there is no default. */
        private static function baseRate(db:Database, code:String):int {
            var v:* = db.scalar("SELECT permille FROM rating_factor WHERE factor_type = 'BASE' AND factor_key = :k", {k: code});
            if (v == null) {
                throw AppError.state("No base rate is set for coverage " + code + ". An administrator must set it in Underwriting.");
            }
            return int(v);
        }

        /** The five property multipliers in order: construction, roof, flood zone, protection, age. */
        private static function multipliers(db:Database, p:Object):Array {
            return [
                factorPermille(db, "CONSTRUCTION", String(p.construction)),
                factorPermille(db, "ROOF", String(p.roof_type)),
                factorPermille(db, "FLOOD_ZONE", String(p.flood_zone)),
                factorPermille(db, "PROTECTION", String(p.protection_class)),
                factorPermille(db, "AGE", ageKey(Number(p.year_built)))
            ];
        }

        private static function ageKey(yearBuilt:Number):String {
            var age:int = int(DateUtil.today().substr(0, 4)) - int(yearBuilt);
            if (age <= AGE_NEW_MAX) {
                return "NEW";
            }
            return age <= AGE_MID_MAX ? "MID" : "OLD";
        }

        private static function scoreOf(m:Array):int {
            var excess:Number = 0;
            for (var i:int = 0; i < m.length; i++) {
                excess += int(m[i]) - 1000;
            }
            var score:int = SCORE_BASE + int(Math.round(excess / SCORE_DIVISOR));
            return score < 0 ? 0 : (score > 100 ? 100 : score);
        }

        private static function validCoverages(coverages:Array):Array {
            if (coverages == null || coverages.length == 0) {
                throw AppError.validation("Choose at least one coverage.");
            }
            var seen:Object = {};
            var out:Array = [];
            for (var i:int = 0; i < coverages.length; i++) {
                var c:Object = coverages[i];
                var code:String = Validate.oneOf(String(c.code), Const.COVERAGE_CODES, "Coverage");
                if (seen.hasOwnProperty(code)) {
                    throw AppError.validation("Coverage " + code + " is listed more than once.");
                }
                seen[code] = true;
                var limit:Number = Validate.positiveCents(Number(c.limitCents), code + " limit");
                var ded:Number = c.deductibleCents == null ? 0 : Validate.nonNegativeCents(Number(c.deductibleCents), code + " deductible");
                out.push({code: code, limitCents: limit, deductibleCents: ded});
            }
            return out;
        }

        /** limit x base x m1..m5 x term, divided by 12 x 1000^6, rounded half-up: computed as floor((2N + D) / (2D)) on digit arrays. */
        private static function coveragePremium(limitCents:Number, base:int, m:Array, term:int):Number {
            var d:Array = digitsOf(limitCents);
            d = scaleBy(d, base);
            for (var i:int = 0; i < m.length; i++) {
                d = scaleBy(d, int(m[i]));
            }
            d = scaleBy(d, term);
            d = scaleBy(d, 2);
            addAt(d, 6, 12);
            d = divideBy(d, 24);
            return digitsToNumber(d.slice(6));
        }

        /** Little-endian base-1000 digits of a non-negative integer. */
        private static function digitsOf(x:Number):Array {
            var d:Array = [];
            var v:Number = x;
            do {
                d.push(v % 1000);
                v = Math.floor(v / 1000);
            } while (v > 0);
            return d;
        }

        private static function scaleBy(d:Array, m:int):Array {
            var out:Array = [];
            var carry:Number = 0;
            for (var i:int = 0; i < d.length; i++) {
                var t:Number = d[i] * m + carry;
                out.push(t % 1000);
                carry = Math.floor(t / 1000);
            }
            while (carry > 0) {
                out.push(carry % 1000);
                carry = Math.floor(carry / 1000);
            }
            return out;
        }

        /** Adds value x 1000^index to the digit array in place. */
        private static function addAt(d:Array, index:int, value:int):void {
            while (d.length <= index) {
                d.push(0);
            }
            var carry:Number = value;
            for (var i:int = index; carry > 0; i++) {
                if (i == d.length) {
                    d.push(0);
                }
                var t:Number = d[i] + carry;
                d[i] = t % 1000;
                carry = Math.floor(t / 1000);
            }
        }

        /** Floor of the digit array divided by a small positive integer. */
        private static function divideBy(d:Array, m:int):Array {
            var out:Array = new Array(d.length);
            var rem:Number = 0;
            for (var i:int = d.length - 1; i >= 0; i--) {
                var cur:Number = rem * 1000 + d[i];
                out[i] = Math.floor(cur / m);
                rem = cur - out[i] * m;
            }
            return out;
        }

        private static function digitsToNumber(d:Array):Number {
            var v:Number = 0;
            for (var i:int = d.length - 1; i >= 0; i--) {
                v = v * 1000 + d[i];
            }
            return v;
        }
    }
}
