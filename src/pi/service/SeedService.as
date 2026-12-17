package pi.service {
    import pi.core.AppError;
    import pi.core.Audit;
    import pi.core.Config;
    import pi.core.Const;
    import pi.core.DateUtil;
    import pi.core.Log;
    import pi.db.Database;
    import pi.security.AuthService;
    import pi.security.Context;
    import pi.security.Permission;
    import pi.security.Session;

    /**
     * Loads and removes synthetic demo data. Both calls are admin-only, need a typed phrase and refuse to touch a
     * database that is not :memory: or a file named pi-demo.db, so the tool cannot be pointed at real data.
     * Records are created through the real services (with temporary sessions for the demo users), so the demo data
     * obeys every business rule. The demo password is used only to create the users; it is never stored in
     * clear text, logged or audited.
     */
    public class SeedService {
        private static const DEMO_FILE:String = "pi-demo.db";
        private static const SEED:int = 20120315;
        private static const CUSTOMERS:int = 100;
        private static const EXTRA_PROPERTIES:int = 50;
        private static const CLAIMS:int = 60;
        private static const TASKS:int = 40;
        private static const DOCUMENTS:int = 60;
        private static const ZERO_HASH:String = "0000000000000000000000000000000000000000000000000000000000000000";

        /** username, display name, role. One per non-admin role plus a second underwriter, adjuster and billing user. */
        private static const USERS:Array = [
            ["demo.underwriter", "Demo Underwriter", Const.ROLE_UNDERWRITER],
            ["demo.underwriter2", "Demo Underwriter Two", Const.ROLE_UNDERWRITER],
            ["demo.adjuster", "Demo Adjuster", Const.ROLE_ADJUSTER],
            ["demo.adjuster2", "Demo Adjuster Two", Const.ROLE_ADJUSTER],
            ["demo.billing", "Demo Billing", Const.ROLE_BILLING],
            ["demo.billing2", "Demo Billing Two", Const.ROLE_BILLING],
            ["demo.csr", "Demo Service Rep", Const.ROLE_CSR],
            ["demo.manager", "Demo Manager", Const.ROLE_MANAGER],
            ["demo.readonly", "Demo Viewer", Const.ROLE_READONLY]
        ];

        /** Child tables first, so no foreign key is ever violated. Policy is cleared in one statement (renewal_of points at itself). */
        private static const RESET_ORDER:Array = ["cession", "commission", "payment", "invoice", "claim_activity", "claim_payment",
            "reserve", "claim", "document", "task", "referral", "moratorium", "coverage", "policy", "property", "customer",
            "treaty", "template", "rating_factor", "job_run", "audit_log", "error_log", "counter"];

        /** True for ":memory:" and for a path whose last segment is exactly pi-demo.db. */
        public static function pathAllowed(path:String):Boolean {
            if (path == null) {
                return false;
            }
            if (path == ":memory:" || path == DEMO_FILE) {
                return true;
            }
            var cut:int = path.length - DEMO_FILE.length;
            if (cut < 1 || path.substr(cut) != DEMO_FILE) {
                return false;
            }
            var sep:String = path.charAt(cut - 1);
            return sep == "\\" || sep == "/";
        }

        public static function load(ctx:Context, phrase:String, initialSecret:String):Object {
            ctx.require(Permission.ADMIN);
            var db:Database = ctx.db;
            if (phrase != Const.PHRASE_LOAD) {
                throw AppError.validation("Type the exact phrase " + Const.PHRASE_LOAD + " to load the demo data.");
            }
            guard(ctx, "seed.load", false);
            if (int(db.scalar("SELECT COUNT(*) FROM customer")) > 0) {
                refuse(ctx, "seed.load", "Demo data can only be loaded into a database with no customers.", AppError.STATE);
            }
            // Checked for every user name up front, so a weak password stops the load before anything is written.
            for (var u:int = 0; u < USERS.length; u++) {
                AuthService.checkPasswordRules(db, initialSecret, String(USERS[u][0]));
            }

            // The marker goes in before any record, so a load that fails halfway can still be cleared by reset().
            db.tx(function():void {
                Config.set(db, Config.DEMO_MARKER_KEY, Const.DEMO_MARKER);
            });
            var st:Object = {db: db, rng: new SeedRandom(SEED), skipped: 0, customers: [], properties: [], policies: [], claimIds: []};
            seedReference(ctx, st);
            seedUsers(ctx, st, initialSecret);
            seedCustomers(st);
            seedPolicies(st);
            seedClaims(st);
            seedBilling(st);
            seedTasks(st);
            seedDocuments(st);

            var counts:Object = countAll(db);
            counts.skipped = int(st.skipped);
            ctx.audit("seed", "demo", "seed.load", Audit.OK, "customers " + counts.customers + ", policies " + counts.policies +
                ", claims " + counts.claims + ", skipped " + counts.skipped);
            Log.info(db, "SeedService.load", "Demo data loaded; skipped records: " + counts.skipped);
            return counts;
        }

        /** Rows deleted per table. The calling admin, schema_version and the demo marker stay. */
        public static function reset(ctx:Context, phrase:String):Object {
            ctx.require(Permission.ADMIN);
            var db:Database = ctx.db;
            if (phrase != Const.PHRASE_RESET) {
                throw AppError.validation("Type the exact phrase " + Const.PHRASE_RESET + " to delete the demo data.");
            }
            guard(ctx, "seed.reset", true);
            var me:Number = ctx.userId;
            var deleted:Object = {};
            db.tx(function():void {
                for (var t:int = 0; t < RESET_ORDER.length; t++) {
                    var table:String = String(RESET_ORDER[t]);
                    deleted[table] = int(db.scalar("SELECT COUNT(*) FROM " + table));
                    db.exec("DELETE FROM " + table);
                }
                deleted.app_user = db.exec("DELETE FROM app_user WHERE id <> :me", {me: me});
                // Written after the deletes, because audit_log was just emptied.
                ctx.audit("seed", "demo", "seed.reset", Audit.OK, "demo data deleted");
            });
            return deleted;
        }

        // ---------------------------------------------------------------- safety checks

        private static function guard(ctx:Context, action:String, markerRequired:Boolean):void {
            if (!pathAllowed(ctx.db.path)) {
                refuse(ctx, action, "Demo tools only run on an in-memory database or a file named " + DEMO_FILE + ".", AppError.DENIED);
            }
            var marker:* = ctx.db.scalar("SELECT value FROM app_config WHERE key = :k", {k: Config.DEMO_MARKER_KEY});
            if (marker == null && markerRequired) {
                refuse(ctx, action, "This database has no demo marker, so it is not treated as demo data.", AppError.DENIED);
            }
            if (marker != null && String(marker) != Const.DEMO_MARKER) {
                refuse(ctx, action, "The database carries a different demo marker.", AppError.DENIED);
            }
        }

        private static function refuse(ctx:Context, action:String, message:String, code:String):void {
            ctx.audit("seed", "demo", action, Audit.DENIED, message);
            throw new AppError(message, code);
        }

        private static function countAll(db:Database):Object {
            return {
                customers: int(db.scalar("SELECT COUNT(*) FROM customer")),
                properties: int(db.scalar("SELECT COUNT(*) FROM property")),
                policies: int(db.scalar("SELECT COUNT(*) FROM policy")),
                claims: int(db.scalar("SELECT COUNT(*) FROM claim")),
                invoices: int(db.scalar("SELECT COUNT(*) FROM invoice")),
                payments: int(db.scalar("SELECT COUNT(*) FROM payment")),
                users: int(db.scalar("SELECT COUNT(*) FROM app_user")),
                tasks: int(db.scalar("SELECT COUNT(*) FROM task")),
                documentsMetadata: int(db.scalar("SELECT COUNT(*) FROM document"))
            };
        }

        // ---------------------------------------------------------------- generators

        private static function seedReference(ctx:Context, st:Object):void {
            var db:Database = st.db;
            try {
                RatingService.seedDefaults(db);
                TemplateService.seedDefaults(db);
            } catch (e1:Error) {
                st.skipped = int(st.skipped) + 1;
            }
            var today:String = DateUtil.today();
            var treaties:Array = [
                {name: "Demo Quota Share", kind: Const.TREATY_QUOTA, cessionBp: 2000, retentionCents: 0, limitCents: 0,
                    effectiveDate: DateUtil.addMonths(today, -12), expiryDate: DateUtil.addMonths(today, 24)},
                {name: "Demo Surplus", kind: Const.TREATY_SURPLUS, cessionBp: 0, retentionCents: 20000000, limitCents: 100000000,
                    effectiveDate: DateUtil.addMonths(today, -12), expiryDate: DateUtil.addMonths(today, 24)}
            ];
            for (var i:int = 0; i < treaties.length; i++) {
                try {
                    ReinsuranceService.createTreaty(ctx, treaties[i]);
                } catch (e2:Error) {
                    st.skipped = int(st.skipped) + 1;
                }
            }
        }

        private static function seedUsers(ctx:Context, st:Object, initialSecret:String):void {
            for (var i:int = 0; i < USERS.length; i++) {
                try {
                    var row:Array = USERS[i] as Array;
                    AuthService.createUser(ctx, String(row[0]), String(row[1]), String(row[2]), initialSecret);
                } catch (e:Error) {
                    st.skipped = int(st.skipped) + 1;
                }
            }
            st.csr = contextFor(st.db, "demo.csr", Const.ROLE_CSR);
            st.uw = contextFor(st.db, "demo.underwriter", Const.ROLE_UNDERWRITER);
            st.uw2 = contextFor(st.db, "demo.underwriter2", Const.ROLE_UNDERWRITER);
            st.adj = contextFor(st.db, "demo.adjuster", Const.ROLE_ADJUSTER);
            st.adj2 = contextFor(st.db, "demo.adjuster2", Const.ROLE_ADJUSTER);
            st.bill = contextFor(st.db, "demo.billing", Const.ROLE_BILLING);
            st.mgr = contextFor(st.db, "demo.manager", Const.ROLE_MANAGER);
        }

        /** A temporary, non-interactive session for a demo user; it exists only for the length of the load. */
        private static function contextFor(db:Database, username:String, role:String):Context {
            var id:* = db.scalar("SELECT id FROM app_user WHERE username = :u", {u: username});
            if (id == null) {
                // Without this user the load cannot continue; the caller reports the missing role rather than seeding half a book.
                throw AppError.notFound("Demo user " + username);
            }
            return new Context(db, new Session(Number(id), username, username, role, 1440));
        }

        private static function seedCustomers(st:Object):void {
            var rng:SeedRandom = st.rng;
            var csr:Context = st.csr;
            for (var n:int = 0; n < CUSTOMERS; n++) {
                try {
                    var place:Object = rng.pick(SeedData.PLACES);
                    var zip:String = String(place.zip3) + pad(rng.nextInt(100), 2);
                    var f:Object = {email: "demo" + (n + 1) + "@example.test", phone: "(555) 010-" + pad(n, 4),
                        address1: rng.range(100, 9899) + " " + rng.pick(SeedData.STREETS), city: place.city, state: place.state,
                        zip: zip, allowDuplicate: true};
                    if (n % 10 == 9) {
                        f.custType = Const.CUST_BUSINESS;
                        f.orgName = rng.pick(SeedData.ORG_NAMES) + " " + (n + 1);
                    } else {
                        f.custType = Const.CUST_INDIVIDUAL;
                        f.firstName = rng.pick(SeedData.FIRST_NAMES);
                        f.lastName = rng.pick(SeedData.LAST_NAMES);
                        f.dob = rng.range(1945, 1990) + "-" + pad(rng.range(1, 12), 2) + "-" + pad(rng.range(1, 28), 2);
                    }
                    var customerId:Number = CustomerService.create(csr, f);
                    st.customers.push({id: customerId, city: place.city, state: place.state, zip: zip});
                } catch (e:Error) {
                    st.skipped = int(st.skipped) + 1;
                }
            }
            // One property each, then a second property for the first customers, which gives 150 properties for 100 customers.
            var total:int = st.customers.length + EXTRA_PROPERTIES;
            for (var p:int = 0; p < total; p++) {
                try {
                    var owner:Object = st.customers[p % st.customers.length];
                    var sqFt:int = rng.range(900, 3500);
                    var propertyId:Number = PropertyService.create(csr, Number(owner.id), {
                        address1: rng.range(100, 9899) + " " + rng.pick(SeedData.STREETS), city: owner.city, state: owner.state,
                        zip: owner.zip, construction: rng.pick(Const.CONSTRUCTION), roofType: rng.pick(Const.ROOF_TYPES),
                        yearBuilt: rng.range(1950, 2010), sqFt: sqFt, stories: rng.range(1, 2),
                        // Zone V would force an underwriting referral for every such property, so the demo avoids it.
                        floodZone: rng.chance(80) ? "X" : "A", protectionClass: rng.range(2, 8),
                        replacementCents: sqFt * 14000});
                    st.properties.push({id: propertyId, replacementCents: sqFt * 14000});
                } catch (e2:Error) {
                    st.skipped = int(st.skipped) + 1;
                }
            }
        }

        private static function seedPolicies(st:Object):void {
            var db:Database = st.db;
            var rng:SeedRandom = st.rng;
            var uw:Context = st.uw;
            var today:String = DateUtil.today();
            for (var i:int = 0; i < st.properties.length; i++) {
                try {
                    var prop:Object = st.properties[i];
                    var limit:Number = Number(prop.replacementCents);
                    // At most 90 days back is allowed, and a start between today and 80 days ago makes most policies Active.
                    var effective:String = DateUtil.addDays(today, -rng.range(0, 80));
                    // Dwelling + other structures + contents is at most 1.6 x 49,000,000 cents, below the 100,000,000 referral line.
                    var coverages:Array = [
                        {code: Const.COV_DWELLING, limitCents: limit, deductibleCents: 100000},
                        {code: Const.COV_OTHER_STRUCT, limitCents: limit / 10, deductibleCents: 100000},
                        {code: Const.COV_CONTENTS, limitCents: limit / 2, deductibleCents: 50000},
                        {code: Const.COV_LIABILITY, limitCents: 30000000, deductibleCents: 0}
                    ];
                    var policyId:Number = PolicyService.createQuote(uw, Number(prop.id), effective, 12, coverages, "AG" + (1 + rng.nextInt(5)));
                    if (PolicyService.submit(uw, policyId) == Const.POL_REFERRED) {
                        // A second underwriter decides, because nobody may decide a referral they raised.
                        var referralId:* = db.scalar("SELECT id FROM referral WHERE policy_id = :p AND status = :s ORDER BY id DESC LIMIT 1",
                            {p: policyId, s: Const.REF_PENDING});
                        UnderwritingService.decide(st.uw2 as Context, Number(referralId), true, "Approved for the demo data.");
                    }
                    PolicyService.bind(uw, policyId, int(rng.pick([1, 2, 4, 12])));
                    st.policies.push({id: policyId, effective: effective});
                } catch (e:Error) {
                    st.skipped = int(st.skipped) + 1;
                }
            }
        }

        private static function seedClaims(st:Object):void {
            var db:Database = st.db;
            var rng:SeedRandom = st.rng;
            var today:String = DateUtil.today();
            for (var j:int = 0; j < CLAIMS && st.policies.length > 0; j++) {
                try {
                    var adj:Context = (j % 2 == 0) ? st.adj as Context : st.adj2 as Context;
                    var pol:Object = st.policies[rng.nextInt(st.policies.length)];
                    var span:int = DateUtil.daysBetween(String(pol.effective), today);
                    var claimId:Number = ClaimService.fnol(adj, {policyId: pol.id, lossDate: DateUtil.addDays(String(pol.effective), rng.range(0, span)),
                        lossType: rng.pick(Const.LOSS_TYPES), description: "Synthetic demo loss " + (j + 1) + "."});
                    st.claimIds.push(claimId);
                    // 0-2 stay Open, 3-4 are under review, 5-9 are approved.
                    var stage:int = rng.nextInt(10);
                    if (stage >= 3) {
                        var indemnity:Number = rng.range(20, 300) * 10000;
                        ClaimService.setReserve(adj, claimId, Const.RES_INDEMNITY, indemnity);
                        ClaimService.setReserve(adj, claimId, Const.RES_EXPENSE, 50000);
                        ClaimService.review(adj, claimId);
                    }
                    if (stage >= 5) {
                        ClaimService.approve(adj, claimId);
                        if (rng.chance(70)) {
                            var paymentId:Number = ClaimService.requestPayment(adj, claimId, "Demo Payee " + (j + 1), Const.PAY_INDEMNITY, indemnity / 2);
                            if (String(db.scalar("SELECT status FROM claim_payment WHERE id = :id", {id: paymentId})) == Const.PAY_PENDING) {
                                ClaimService.approvePayment(st.mgr as Context, paymentId);
                            }
                            if (rng.chance(60)) {
                                ClaimService.issuePayment(adj, paymentId);
                            }
                        }
                    }
                } catch (e:Error) {
                    st.skipped = int(st.skipped) + 1;
                }
            }
        }

        private static function seedBilling(st:Object):void {
            var db:Database = st.db;
            var rng:SeedRandom = st.rng;
            var bill:Context = st.bill;
            var today:String = DateUtil.today();
            var serial:int = 0;
            for (var i:int = 0; i < st.policies.length; i++) {
                var invoices:Array = db.query("SELECT id, amount_cents, paid_cents FROM invoice WHERE policy_id = :p ORDER BY installment_no",
                    {p: st.policies[i].id});
                for (var k:int = 0; k < invoices.length; k++) {
                    // The first installment is usually paid; later ones mostly stay open so the overdue job has work.
                    if (!rng.chance(k == 0 ? 75 : 25)) {
                        continue;
                    }
                    try {
                        serial++;
                        var inv:Object = invoices[k];
                        BillingService.recordPayment(bill, Number(inv.id), Number(inv.amount_cents) - Number(inv.paid_cents),
                            String(rng.pick(Const.METHODS)), "DEMO-" + pad(serial, 5), today);
                    } catch (e:Error) {
                        st.skipped = int(st.skipped) + 1;
                    }
                }
            }
        }

        private static function seedTasks(st:Object):void {
            var rng:SeedRandom = st.rng;
            var uw:Context = st.uw;
            var today:String = DateUtil.today();
            for (var n:int = 0; n < TASKS && st.customers.length > 0; n++) {
                try {
                    var who:Array = USERS[rng.nextInt(USERS.length - 1)] as Array;
                    TaskService.create(uw, {kind: rng.pick([Const.TASK_TASK, Const.TASK_DIARY]), title: "Demo follow-up " + (n + 1),
                        description: "Synthetic demo task.", dueDate: DateUtil.addDays(today, rng.range(1, 30)),
                        priority: rng.pick(Const.PRIORITIES), assignedTo: String(who[0]), relatedType: "Customer",
                        relatedId: st.customers[rng.nextInt(st.customers.length)].id});
                } catch (e:Error) {
                    st.skipped = int(st.skipped) + 1;
                }
            }
        }

        /** Metadata rows only: DocumentService writes real files, and the demo must not create files for fake documents. */
        private static function seedDocuments(st:Object):void {
            var db:Database = st.db;
            var rng:SeedRandom = st.rng;
            var stamp:String = DateUtil.stamp();
            for (var n:int = 0; n < DOCUMENTS; n++) {
                try {
                    var ownerType:String = "Customer";
                    var ownerId:Number = 0;
                    var kind:int = rng.nextInt(3);
                    if (kind == 1 && st.policies.length > 0) {
                        ownerType = "Policy";
                        ownerId = Number(st.policies[rng.nextInt(st.policies.length)].id);
                    } else if (kind == 2 && st.claimIds.length > 0) {
                        ownerType = "Claim";
                        ownerId = Number(st.claimIds[rng.nextInt(st.claimIds.length)]);
                    } else if (st.customers.length > 0) {
                        ownerId = Number(st.customers[rng.nextInt(st.customers.length)].id);
                    } else {
                        continue;
                    }
                    db.insert("INSERT INTO document (owner_type, owner_id, filename, stored_name, size_bytes, mime, sha256, uploaded_by, " +
                        "uploaded_at, note) VALUES (:ot, :oid, :fname, :sname, :size, :mime, :sha, :who, :ts, :note)",
                        {ot: ownerType, oid: ownerId, fname: "demo-document-" + (n + 1) + ".pdf", sname: "demo-" + pad(n + 1, 5) + ".bin",
                            size: rng.range(10, 400) * 1024, mime: "application/pdf", sha: ZERO_HASH, who: "demo.csr", ts: stamp,
                            note: "Synthetic metadata only; no file is stored."});
                } catch (e:Error) {
                    st.skipped = int(st.skipped) + 1;
                }
            }
        }

        private static function pad(value:int, width:int):String {
            var s:String = String(value);
            while (s.length < width) {
                s = "0" + s;
            }
            return s;
        }
    }
}
