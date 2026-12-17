package pi.test {
    import pi.core.AppError;
    import pi.core.Clock;
    import pi.core.Const;
    import pi.db.Database;
    import pi.security.Context;
    import pi.service.CustomerService;

    /**
     * Customer maintenance. TestSupport.newDb() fixes the clock at 2012-03-15 12:00:00 UTC. The fixture individual
     * (dob 1980-05-01) is 31 years old on that date. Refusals are checked as AppError codes; no test runs a compiler.
     */
    public class CustomerTest extends TestCase {
        private var db:Database;
        private var ctx:Context;

        override public function setUp():void {
            db = TestSupport.newDb();
            ctx = TestSupport.adminCtx(db);
        }

        override public function tearDown():void {
            db.close();
            Clock.clear();
        }

        /** A valid individual; overrides replace single keys. Pass email: "" to leave the email out. */
        private function ada(overrides:Object = null):Object {
            var f:Object = {custType: Const.CUST_INDIVIDUAL, firstName: "Ada", lastName: "Lovelace", dob: "1980-05-01",
                email: "ada@example.test", phone: "(512) 555-0100", address1: "1 Test Way", city: "Austin", state: "tx", zip: "73301"};
            for (var k:String in overrides) {
                f[k] = overrides[k];
            }
            return f;
        }

        override public function register():void {
            add("create stores a normalized individual with a CUS reference", function():void {
                var id:Number = CustomerService.create(ctx, ada());
                var row:Object = CustomerService.get(ctx, id);
                assertEquals("CUS-000001", String(row.ref));
                assertEquals("TX", String(row.state));
                assertEquals("Active", String(row.status));
                assertEquals("(512) 555-0100", String(row.phone));
                assertEquals(1, TestSupport.auditCount(db, "customer.create", "OK"));
            });

            add("a business needs an organization name", function():void {
                var f:Object = {custType: Const.CUST_BUSINESS, address1: "9 Main St", city: "Dallas", state: "TX", zip: "75201"};
                assertThrows(function():void { CustomerService.create(ctx, f); }, AppError.VALIDATION);
                assertEquals(0, TestSupport.count(db, "customer"));
            });

            add("an individual must be 18 on the given date; the 18th birthday itself is accepted", function():void {
                // dob 1994-03-15 +216 months = 2012-03-15, not after today: accepted
                CustomerService.create(ctx, ada({dob: "1994-03-15", email: ""}));
                // dob 1994-03-16 +216 months = 2012-03-16, after today: refused
                assertThrows(function():void { CustomerService.create(ctx, ada({dob: "1994-03-16", lastName: "Byron", email: ""})); },
                    AppError.VALIDATION);
            });

            add("invalid state, ZIP or missing first name are refused", function():void {
                assertThrows(function():void { CustomerService.create(ctx, ada({state: "XX", email: ""})); }, AppError.VALIDATION);
                assertThrows(function():void { CustomerService.create(ctx, ada({zip: "7330", email: ""})); }, AppError.VALIDATION);
                assertThrows(function():void { CustomerService.create(ctx, ada({firstName: "", email: ""})); }, AppError.VALIDATION);
                assertEquals(0, TestSupport.count(db, "customer"));
            });

            add("a duplicate email conflicts ignoring case until allowDuplicate is set", function():void {
                CustomerService.create(ctx, ada());
                assertThrows(function():void {
                    CustomerService.create(ctx, ada({firstName: "Grace", lastName: "Hopper", email: "ADA@example.test", zip: "10001"}));
                }, AppError.CONFLICT);
                assertEquals(1, TestSupport.count(db, "customer"));
                // the refused create never reached Ref.next, so this customer takes CUS-000002
                var second:Number = CustomerService.create(ctx, ada({firstName: "Grace", lastName: "Hopper", email: "ADA@example.test",
                    zip: "10001", allowDuplicate: true}));
                assertEquals(2, TestSupport.count(db, "customer"));
                assertEquals("CUS-000002", String(CustomerService.get(ctx, second).ref));
            });

            add("a duplicate is name and ZIP for individuals and organization and ZIP for businesses", function():void {
                CustomerService.create(ctx, ada({email: ""}));
                assertThrows(function():void { CustomerService.create(ctx, ada({email: ""})); }, AppError.CONFLICT);
                // same name, other ZIP: not a duplicate
                CustomerService.create(ctx, ada({email: "", zip: "73302"}));
                var biz:Object = {custType: Const.CUST_BUSINESS, orgName: "Acme Ltd", address1: "9 Main St", city: "Dallas",
                    state: "TX", zip: "75201"};
                CustomerService.create(ctx, biz);
                assertThrows(function():void { CustomerService.create(ctx, biz); }, AppError.CONFLICT);
                assertEquals(3, TestSupport.count(db, "customer"));
            });

            add("update changes only the keys it is given", function():void {
                var id:Number = CustomerService.create(ctx, ada());
                CustomerService.update(ctx, id, {phone: "(512) 555-0199"});
                var row:Object = CustomerService.get(ctx, id);
                assertEquals("(512) 555-0199", String(row.phone));
                assertEquals("Ada", String(row.first_name));
                assertEquals("ada@example.test", String(row.email));
                assertEquals(1, TestSupport.auditCount(db, "customer.update", "OK"));
            });

            add("setStatus Inactive is refused while a policy is Active and allowed once it is Expired", function():void {
                // 100,000 cents premium; BillingFixture policies start Active
                var policy:Number = BillingFixture.policy(db, 100000);
                var cid:Number = BillingFixture.customerOf(db, policy);
                assertThrows(function():void { CustomerService.setStatus(ctx, cid, Const.CUST_INACTIVE); }, AppError.STATE);
                assertEquals("Active", String(CustomerService.get(ctx, cid).status));
                db.exec("UPDATE policy SET status = 'Expired' WHERE id = :id", {id: policy});
                CustomerService.setStatus(ctx, cid, Const.CUST_INACTIVE);
                assertEquals("Inactive", String(CustomerService.get(ctx, cid).status));
                CustomerService.setStatus(ctx, cid, Const.CUST_ACTIVE);
                assertEquals("Active", String(CustomerService.get(ctx, cid).status));
                // the refused attempt wrote no audit row
                assertEquals(2, TestSupport.auditCount(db, "customer.status", "OK"));
            });

            add("search matches name, email and reference and respects the limit", function():void {
                CustomerService.create(ctx, ada());
                CustomerService.create(ctx, ada({firstName: "Grace", lastName: "Hopper", email: "grace@example.test", zip: "10001"}));
                assertEquals(1, CustomerService.search(ctx, "lovel", "", "", 0).length);
                assertEquals(1, CustomerService.search(ctx, "grace@example", "", "", 0).length);
                assertEquals(1, CustomerService.search(ctx, "CUS-000002", "", "", 0).length);
                // % is escaped, so it matches only a literal percent sign
                assertEquals(0, CustomerService.search(ctx, "%", "", "", 0).length);
                assertEquals(0, CustomerService.search(ctx, "", "Business", "", 0).length);
                assertEquals(1, CustomerService.search(ctx, "", "", "", 1).length);
            });

            add("findDuplicates reports a match by email and nothing for a new person", function():void {
                CustomerService.create(ctx, ada());
                assertEquals(1, CustomerService.findDuplicates(ctx, ada({firstName: "X", lastName: "Y", zip: "10001"})).length);
                assertEquals(0, CustomerService.findDuplicates(ctx, ada({firstName: "New", lastName: "Person",
                    email: "new@example.test", zip: "10001"})).length);
            });

            add("history lists the customer's audit rows newest first", function():void {
                var id:Number = CustomerService.create(ctx, ada());
                CustomerService.update(ctx, id, {phone: "(512) 555-0199"});
                var rows:Array = CustomerService.history(ctx, id);
                assertEquals(2, rows.length);
                assertEquals("customer.update", String(rows[0].action));
                assertEquals("customer.create", String(rows[1].action));
            });

            add("policiesOf lists the policies of one customer", function():void {
                var policy:Number = BillingFixture.policy(db, 100000);
                var list:Array = CustomerService.policiesOf(ctx, BillingFixture.customerOf(db, policy));
                assertEquals(1, list.length);
                assertEquals(policy, Number(list[0].id));
            });

            add("a read-only role cannot create, and the denial is audited", function():void {
                var reader:Context = TestSupport.ctxFor(db, Const.ROLE_READONLY);
                assertThrows(function():void { CustomerService.create(reader, ada()); }, AppError.DENIED);
                assertEquals(1, TestSupport.auditCount(db, "require", "DENIED"));
                assertEquals(0, TestSupport.count(db, "customer"));
                assertEquals(0, CustomerService.search(reader, "", "", "", 0).length);
            });

            add("a failing audit insert rolls the customer and its reference back", function():void {
                db.failOnSql = "INSERT INTO audit_log";
                assertThrows(function():void { CustomerService.create(ctx, ada()); }, AppError.DB);
                assertEquals(0, TestSupport.count(db, "customer"));
                // the counter update was rolled back too, so the next customer is CUS-000001
                assertEquals("CUS-000001", String(CustomerService.get(ctx, CustomerService.create(ctx, ada())).ref));
            });
        }
    }
}
