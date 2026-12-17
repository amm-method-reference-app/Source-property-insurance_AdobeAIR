package pi.test {
    import pi.core.AppError;
    import pi.core.Clock;
    import pi.core.Const;
    import pi.db.Database;
    import pi.security.Context;
    import pi.service.CustomerService;
    import pi.service.PropertyService;
    import pi.service.RatingService;

    /**
     * Property maintenance. newDb() fixes the clock at 2012-03-15, so a year built of 1900 is 112 years old (OLD).
     * Risk values come from the RatingTest worked examples: default factors, stored score = 30 + round(excess / 20).
     */
    public class PropertyTest extends TestCase {
        private var db:Database;
        private var csr:Context;
        private var customerId:Number;

        override public function setUp():void {
            db = TestSupport.newDb();
            RatingService.seedDefaults(db);
            csr = TestSupport.ctxFor(db, Const.ROLE_CSR);
            customerId = CustomerService.create(csr, {custType: Const.CUST_INDIVIDUAL, firstName: "Ada", lastName: "Lovelace",
                dob: "1980-05-01", address1: "1 Test Way", city: "Austin", state: "TX", zip: "73301"});
        }

        override public function tearDown():void {
            db.close();
            Clock.clear();
        }

        /** A valid masonry house built 1990 (MID age band), flood zone X, protection 5: every multiplier is 1000, so risk = 30. */
        private function house(overrides:Object = null):Object {
            var f:Object = {address1: "1 Test Way", city: "Austin", state: "tx", zip: "73301", construction: "Masonry",
                roofType: "Asphalt", yearBuilt: 1990, sqFt: 1800, stories: 1, floodZone: "X", protectionClass: 5,
                replacementCents: 30000000};
            for (var k:String in overrides) {
                f[k] = overrides[k];
            }
            return f;
        }

        override public function register():void {
            add("create stores the house with a computed risk score and tier", function():void {
                var id:Number = PropertyService.create(csr, customerId, house());
                var row:Object = PropertyService.get(csr, id);
                assertEquals(customerId, Number(row.customer_id));
                assertEquals("TX", String(row.state));
                assertEquals(30, Number(row.risk_score));
                assertEquals(Const.TIER_LOW, String(row.risk_tier));
                assertEquals(1, TestSupport.auditCount(db, "property.create", "OK"));
            });

            add("risk is computed from the attributes: Frame, Wood, flood A, protection 9, built 1900 gives 88 High", function():void {
                // excess 100 + 200 + 400 + 300 + 150 = 1150; 30 + round(57.5) = 88
                var id:Number = PropertyService.create(csr, customerId, house({construction: "Frame", roofType: "Wood",
                    yearBuilt: 1900, floodZone: "A", protectionClass: 9}));
                var row:Object = PropertyService.get(csr, id);
                assertEquals(88, Number(row.risk_score));
                assertEquals(Const.TIER_HIGH, String(row.risk_tier));
            });

            add("a risk score sent by the caller is ignored", function():void {
                var id:Number = PropertyService.create(csr, customerId, house({riskScore: 99, risk_tier: "High", risk_score: 99}));
                assertEquals(30, Number(PropertyService.get(csr, id).risk_score));
            });

            add("invalid attributes are refused with VALIDATION and nothing is stored", function():void {
                assertThrows(function():void { PropertyService.create(csr, customerId, house({yearBuilt: 1799})); }, AppError.VALIDATION);
                assertThrows(function():void { PropertyService.create(csr, customerId, house({yearBuilt: 2013})); }, AppError.VALIDATION);
                assertThrows(function():void { PropertyService.create(csr, customerId, house({sqFt: 0})); }, AppError.VALIDATION);
                assertThrows(function():void { PropertyService.create(csr, customerId, house({stories: 0})); }, AppError.VALIDATION);
                assertThrows(function():void { PropertyService.create(csr, customerId, house({protectionClass: 11})); }, AppError.VALIDATION);
                assertThrows(function():void { PropertyService.create(csr, customerId, house({construction: "Brick"})); }, AppError.VALIDATION);
                assertThrows(function():void { PropertyService.create(csr, customerId, house({roofType: "Slate"})); }, AppError.VALIDATION);
                assertThrows(function():void { PropertyService.create(csr, customerId, house({floodZone: "B"})); }, AppError.VALIDATION);
                assertThrows(function():void { PropertyService.create(csr, customerId, house({zip: "7330"})); }, AppError.VALIDATION);
                assertThrows(function():void { PropertyService.create(csr, customerId, house({replacementCents: 0})); }, AppError.VALIDATION);
                assertThrows(function():void { PropertyService.create(csr, customerId, house({replacementCents: 100.5})); }, AppError.VALIDATION);
                assertEquals(0, TestSupport.count(db, "property"));
            });

            add("create refuses a customer that does not exist", function():void {
                assertThrows(function():void { PropertyService.create(csr, 999, house()); }, AppError.NOT_FOUND);
            });

            add("update changes only the keys it is given and recomputes the risk", function():void {
                var id:Number = PropertyService.create(csr, customerId, house());
                // flood V = 1800: excess 800; 800 / 20 = 40; score 70, High
                PropertyService.update(csr, id, {floodZone: "V"});
                var row:Object = PropertyService.get(csr, id);
                assertEquals("V", String(row.flood_zone));
                assertEquals(70, Number(row.risk_score));
                assertEquals(Const.TIER_HIGH, String(row.risk_tier));
                assertEquals(30000000, Number(row.replacement_cents));
                assertEquals("Masonry", String(row.construction));
                assertEquals(1, TestSupport.auditCount(db, "property.update", "OK"));
            });

            add("update of a missing property is NOT_FOUND", function():void {
                assertThrows(function():void { PropertyService.update(csr, 42, {sqFt: 1500}); }, AppError.NOT_FOUND);
            });

            add("listForCustomer returns only that customer's properties, in id order", function():void {
                PropertyService.create(csr, customerId, house());
                PropertyService.create(csr, customerId, house({address1: "2 Test Way"}));
                var other:Number = CustomerService.create(csr, {custType: Const.CUST_INDIVIDUAL, firstName: "Grace",
                    lastName: "Hopper", dob: "1970-12-09", address1: "3 Test Way", city: "Austin", state: "TX", zip: "73302"});
                PropertyService.create(csr, other, house({address1: "3 Test Way"}));
                var list:Array = PropertyService.listForCustomer(csr, customerId);
                assertEquals(2, list.length);
                assertEquals("1 Test Way", String(list[0].address1));
                assertEquals("2 Test Way", String(list[1].address1));
                assertEquals(0, PropertyService.listForCustomer(csr, 999).length);
            });

            add("a read-only role can read but cannot create or update, and the denial is audited", function():void {
                var id:Number = PropertyService.create(csr, customerId, house());
                var reader:Context = TestSupport.ctxFor(db, Const.ROLE_READONLY);
                assertThrows(function():void { PropertyService.create(reader, customerId, house()); }, AppError.DENIED);
                assertThrows(function():void { PropertyService.update(reader, id, {sqFt: 1500}); }, AppError.DENIED);
                assertEquals(2, TestSupport.auditCount(db, "require", "DENIED"));
                assertEquals(1, TestSupport.count(db, "property"));
                assertEquals(1, PropertyService.listForCustomer(reader, customerId).length);
            });

            add("a failing audit write rolls the property insert back", function():void {
                db.failOnSql = "INSERT INTO audit_log";
                assertThrows(function():void { PropertyService.create(csr, customerId, house()); }, AppError.DB);
                assertEquals(0, TestSupport.count(db, "property"));
            });

            add("a failing audit write rolls an update back to the stored values", function():void {
                var id:Number = PropertyService.create(csr, customerId, house());
                db.failOnSql = "INSERT INTO audit_log";
                assertThrows(function():void { PropertyService.update(csr, id, {floodZone: "V"}); }, AppError.DB);
                var row:Object = PropertyService.get(csr, id);
                assertEquals("X", String(row.flood_zone));
                assertEquals(30, Number(row.risk_score));
            });
        }
    }
}
