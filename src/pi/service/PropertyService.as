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
     * Insured properties. Every method is static.
     * risk_score and risk_tier are always recomputed by RatingService from the stored attributes; the caller cannot set them.
     * update() merges like CustomerService.update: a key missing from f keeps the stored value.
     */
    public class PropertyService {
        private static const YEAR_MIN:int = 1800;
        private static const SQFT_MAX:int = 10000000;
        private static const STORIES_MAX:int = 99;

        /** f key -> property column, for the attributes that are stored as text or integers. */
        private static const FIELD_COLUMNS:Object = {
            address1: "address1", city: "city", state: "state", zip: "zip", construction: "construction", roofType: "roof_type",
            yearBuilt: "year_built", sqFt: "sq_ft", stories: "stories", floodZone: "flood_zone", protectionClass: "protection_class",
            replacementCents: "replacement_cents"
        };

        public static function listForCustomer(ctx:Context, customerId:Number):Array {
            ctx.require(Permission.CUSTOMER_READ);
            Validate.id(customerId, "Customer");
            return ctx.db.query("SELECT * FROM property WHERE customer_id = :id ORDER BY id", {id: customerId});
        }

        public static function get(ctx:Context, id:Number):Object {
            ctx.require(Permission.CUSTOMER_READ);
            return load(ctx.db, id);
        }

        public static function create(ctx:Context, customerId:Number, f:Object):Number {
            ctx.require(Permission.CUSTOMER_WRITE);
            Validate.id(customerId, "Customer");
            var customer:Object = ctx.db.one("SELECT id FROM customer WHERE id = :id", {id: customerId});
            if (customer == null) {
                throw AppError.notFound("Customer");
            }
            return ctx.db.tx(function():Number {
                var v:Object = normalize(f, null);
                var now:String = DateUtil.stamp();
                var score:int = RatingService.riskScore(ctx.db, v);
                var id:Number = ctx.db.insert(
                    "INSERT INTO property (customer_id, address1, city, state, zip, construction, roof_type, year_built, sq_ft, stories, " +
                    "flood_zone, protection_class, replacement_cents, risk_score, risk_tier, created_at, updated_at) VALUES " +
                    "(:cid, :address1, :city, :state, :zip, :construction, :roof_type, :year_built, :sq_ft, :stories, :flood_zone, " +
                    ":protection_class, :replacement_cents, :score, :tier, :created, :updated)",
                    {cid: customerId, address1: v.address1, city: v.city, state: v.state, zip: v.zip, construction: v.construction,
                        roof_type: v.roof_type, year_built: v.year_built, sq_ft: v.sq_ft, stories: v.stories, flood_zone: v.flood_zone,
                        protection_class: v.protection_class, replacement_cents: v.replacement_cents, score: score,
                        tier: RatingService.riskTier(score), created: now, updated: now});
                ctx.audit("property", id, "property.create", Audit.OK, "customer " + customerId);
                return id;
            });
        }

        public static function update(ctx:Context, id:Number, f:Object):void {
            ctx.require(Permission.CUSTOMER_WRITE);
            Validate.id(id, "Property");
            ctx.db.tx(function():void {
                var existing:Object = load(ctx.db, id);
                var v:Object = normalize(f, existing);
                var score:int = RatingService.riskScore(ctx.db, v);
                ctx.db.exec(
                    "UPDATE property SET address1 = :address1, city = :city, state = :state, zip = :zip, construction = :construction, " +
                    "roof_type = :roof_type, year_built = :year_built, sq_ft = :sq_ft, stories = :stories, flood_zone = :flood_zone, " +
                    "protection_class = :protection_class, replacement_cents = :replacement_cents, risk_score = :score, risk_tier = :tier, " +
                    "updated_at = :now WHERE id = :id",
                    {address1: v.address1, city: v.city, state: v.state, zip: v.zip, construction: v.construction, roof_type: v.roof_type,
                        year_built: v.year_built, sq_ft: v.sq_ft, stories: v.stories, flood_zone: v.flood_zone,
                        protection_class: v.protection_class, replacement_cents: v.replacement_cents, score: score,
                        tier: RatingService.riskTier(score), now: DateUtil.stamp(), id: id});
                ctx.audit("property", id, "property.update", Audit.OK, null);
            });
        }

        private static function load(db:Database, id:Number):Object {
            Validate.id(id, "Property");
            var row:Object = db.one("SELECT * FROM property WHERE id = :id", {id: id});
            if (row == null) {
                throw AppError.notFound("Property");
            }
            return row;
        }

        /** Validated values keyed by column name (the same keys the risk and insert code use). */
        private static function normalize(f:Object, existing:Object):Object {
            if (f == null) {
                throw AppError.validation("Property details are required.");
            }
            var raw:Object = {};
            for (var key:String in FIELD_COLUMNS) {
                var col:String = FIELD_COLUMNS[key];
                var given:Boolean = f.hasOwnProperty(key) && f[key] !== undefined && f[key] !== null;
                raw[col] = given ? f[key] : (existing == null ? null : existing[col]);
            }
            var v:Object = {};
            v.address1 = Validate.required(raw.address1, "Address");
            v.city = Validate.required(raw.city, "City");
            Validate.maxLen(v.address1, 120, "Address");
            Validate.maxLen(v.city, 60, "City");
            Validate.noControl(v.address1, "Address");
            Validate.noControl(v.city, "City");
            v.state = Validate.state(String(raw.state));
            v.zip = Validate.zip(String(raw.zip));
            v.construction = Validate.oneOf(String(raw.construction), Const.CONSTRUCTION, "Construction");
            v.roof_type = Validate.oneOf(String(raw.roof_type), Const.ROOF_TYPES, "Roof type");
            v.year_built = Validate.intRange(raw.year_built, YEAR_MIN, int(DateUtil.today().substr(0, 4)), "Year built");
            v.sq_ft = Validate.intRange(raw.sq_ft, 1, SQFT_MAX, "Square feet");
            v.stories = Validate.intRange(raw.stories == null ? 1 : raw.stories, 1, STORIES_MAX, "Stories");
            v.flood_zone = Validate.oneOf(String(raw.flood_zone == null ? "X" : raw.flood_zone), Const.FLOOD_ZONES, "Flood zone");
            v.protection_class = Validate.intRange(raw.protection_class == null ? 5 : raw.protection_class, 1, 10, "Protection class");
            v.replacement_cents = Validate.positiveCents(Number(raw.replacement_cents), "Replacement cost");
            return v;
        }
    }
}
