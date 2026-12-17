package pi.service {
    import pi.core.AppError;
    import pi.core.Audit;
    import pi.core.Config;
    import pi.core.Const;
    import pi.core.DateUtil;
    import pi.core.Ref;
    import pi.core.Validate;
    import pi.db.Database;
    import pi.security.Context;
    import pi.security.Permission;

    /**
     * Customers (individuals and businesses). Every method is static.
     * update() merges: a key missing from f keeps the stored value, so a caller may send only what changed.
     * Duplicate rule for create(): same email (ignoring case), or same name and ZIP (organization and ZIP for a business).
     */
    public class CustomerService {
        private static const MIN_AGE_MONTHS:int = 18 * 12;

        /** f key -> customer column. */
        private static const FIELD_COLUMNS:Object = {
            custType: "cust_type", firstName: "first_name", lastName: "last_name", orgName: "org_name", email: "email",
            phone: "phone", dob: "dob", address1: "address1", city: "city", state: "state", zip: "zip"
        };

        public static function search(ctx:Context, text:String, custType:String, status:String, limit:int = 0):Array {
            ctx.require(Permission.CUSTOMER_READ);
            var where:Array = [];
            var p:Object = {};
            var t:String = Validate.trim(text);
            if (t.length > 0) {
                where.push("(first_name || ' ' || last_name LIKE :t ESCAPE '\\' OR org_name LIKE :t ESCAPE '\\' OR email LIKE :t ESCAPE '\\'" +
                    " OR ref LIKE :t ESCAPE '\\' OR phone LIKE :t ESCAPE '\\')");
                p.t = "%" + Database.likeEscape(t) + "%";
            }
            if (custType != null && custType != "") {
                where.push("cust_type = :ct");
                p.ct = Validate.oneOf(custType, [Const.CUST_INDIVIDUAL, Const.CUST_BUSINESS], "Customer type");
            }
            if (status != null && status != "") {
                where.push("status = :st");
                p.st = Validate.oneOf(status, [Const.CUST_ACTIVE, Const.CUST_INACTIVE], "Status");
            }
            var sql:String = "SELECT * FROM customer" + (where.length > 0 ? " WHERE " + where.join(" AND ") : "") +
                " ORDER BY COALESCE(last_name, org_name), first_name, id LIMIT " + Config.boundedLimit(ctx.db, limit);
            return ctx.db.query(sql, p);
        }

        public static function get(ctx:Context, id:Number):Object {
            ctx.require(Permission.CUSTOMER_READ);
            return load(ctx.db, id);
        }

        public static function create(ctx:Context, f:Object):Number {
            ctx.require(Permission.CUSTOMER_WRITE);
            var v:Object = normalize(f, null);
            var allow:Boolean = f.allowDuplicate === true;
            return ctx.db.tx(function():Number {
                if (!allow) {
                    var dups:Array = duplicatesOf(ctx.db, v, 0);
                    if (dups.length > 0) {
                        throw new AppError("A customer with the same email or name and ZIP already exists (" + dups[0].ref + ").", AppError.CONFLICT);
                    }
                }
                var now:String = DateUtil.stamp();
                var ref:String = Ref.next(ctx.db, Ref.CUSTOMER);
                var id:Number = ctx.db.insert(
                    "INSERT INTO customer (ref, cust_type, first_name, last_name, org_name, email, phone, dob, address1, city, state, zip, " +
                    "status, created_at, updated_at, created_by) VALUES (:ref, :cust_type, :first_name, :last_name, :org_name, :email, :phone, " +
                    ":dob, :address1, :city, :state, :zip, 'Active', :created, :updated, :creator)",
                    {ref: ref, cust_type: v.cust_type, first_name: v.first_name, last_name: v.last_name, org_name: v.org_name,
                        email: v.email, phone: v.phone, dob: v.dob, address1: v.address1, city: v.city, state: v.state, zip: v.zip,
                        created: now, updated: now, creator: ctx.username});
                ctx.audit("customer", id, "customer.create", Audit.OK, ref + (allow ? " (duplicate allowed)" : ""));
                return id;
            });
        }

        public static function update(ctx:Context, id:Number, f:Object):void {
            ctx.require(Permission.CUSTOMER_WRITE);
            Validate.id(id, "Customer");
            ctx.db.tx(function():void {
                var v:Object = normalize(f, load(ctx.db, id));
                ctx.db.exec(
                    "UPDATE customer SET cust_type = :cust_type, first_name = :first_name, last_name = :last_name, org_name = :org_name, " +
                    "email = :email, phone = :phone, dob = :dob, address1 = :address1, city = :city, state = :state, zip = :zip, " +
                    "updated_at = :now WHERE id = :id",
                    {cust_type: v.cust_type, first_name: v.first_name, last_name: v.last_name, org_name: v.org_name, email: v.email,
                        phone: v.phone, dob: v.dob, address1: v.address1, city: v.city, state: v.state, zip: v.zip,
                        now: DateUtil.stamp(), id: id});
                ctx.audit("customer", id, "customer.update", Audit.OK, null);
            });
        }

        /** Inactive is refused while the customer has an Active or Bound policy; reactivating is always allowed. */
        public static function setStatus(ctx:Context, id:Number, status:String):void {
            ctx.require(Permission.CUSTOMER_WRITE);
            var next:String = Validate.oneOf(status, [Const.CUST_ACTIVE, Const.CUST_INACTIVE], "Status");
            ctx.db.tx(function():void {
                load(ctx.db, id);
                if (next == Const.CUST_INACTIVE) {
                    var live:Number = Number(ctx.db.scalar("SELECT COUNT(*) FROM policy WHERE customer_id = :id AND status IN ('Active','Bound')", {id: id}));
                    if (live > 0) {
                        throw AppError.state("The customer has " + live + " Active or Bound policies. Cancel or let them expire first.");
                    }
                }
                ctx.db.exec("UPDATE customer SET status = :s, updated_at = :now WHERE id = :id", {s: next, now: DateUtil.stamp(), id: id});
                ctx.audit("customer", id, "customer.status", Audit.OK, next);
            });
        }

        /** Existing customers that look like f. Reads only; create() uses the same rule. */
        public static function findDuplicates(ctx:Context, f:Object):Array {
            ctx.require(Permission.CUSTOMER_READ);
            if (f == null) {
                throw AppError.validation("Customer details are required.");
            }
            var v:Object = {};
            for (var key:String in FIELD_COLUMNS) {
                v[FIELD_COLUMNS[key]] = txt(f[key]);
            }
            return duplicatesOf(ctx.db, v, 0);
        }

        public static function policiesOf(ctx:Context, id:Number):Array {
            ctx.require(Permission.CUSTOMER_READ);
            load(ctx.db, id);
            return ctx.db.query("SELECT * FROM policy WHERE customer_id = :id ORDER BY id DESC", {id: id});
        }

        /** Audit rows for the customer, newest first. */
        public static function history(ctx:Context, id:Number):Array {
            ctx.require(Permission.CUSTOMER_READ);
            load(ctx.db, id);
            return ctx.db.query("SELECT * FROM audit_log WHERE entity = 'customer' AND entity_id = :id ORDER BY id DESC LIMIT " +
                Config.searchLimit(ctx.db), {id: String(id)});
        }

        private static function load(db:Database, id:Number):Object {
            Validate.id(id, "Customer");
            var row:Object = db.one("SELECT * FROM customer WHERE id = :id", {id: id});
            if (row == null) {
                throw AppError.notFound("Customer");
            }
            return row;
        }

        /** Text of an input value; null and undefined become "" (String(null) would give "null"). */
        private static function txt(v:*):String {
            return v == null ? "" : Validate.trim(String(v));
        }

        private static function orNull(s:String):String {
            return s.length == 0 ? null : s;
        }

        /** Validated, trimmed values keyed by column name. `existing` supplies values for keys absent from f. */
        private static function normalize(f:Object, existing:Object):Object {
            if (f == null) {
                throw AppError.validation("Customer details are required.");
            }
            var raw:Object = {};
            for (var key:String in FIELD_COLUMNS) {
                var col:String = FIELD_COLUMNS[key];
                var given:Boolean = f.hasOwnProperty(key) && f[key] !== undefined;
                raw[col] = given ? txt(f[key]) : (existing == null ? "" : txt(existing[col]));
            }
            var type:String = Validate.oneOf(raw.cust_type, [Const.CUST_INDIVIDUAL, Const.CUST_BUSINESS], "Customer type");
            var v:Object = {cust_type: type};
            if (type == Const.CUST_INDIVIDUAL) {
                v.first_name = Validate.required(raw.first_name, "First name");
                v.last_name = Validate.required(raw.last_name, "Last name");
                v.org_name = null;
                v.dob = checkDob(raw.dob);
            } else {
                v.org_name = Validate.required(raw.org_name, "Organization name");
                v.first_name = orNull(raw.first_name);
                v.last_name = orNull(raw.last_name);
                v.dob = null;
            }
            Validate.maxLen(v.first_name, 60, "First name");
            Validate.maxLen(v.last_name, 60, "Last name");
            Validate.maxLen(v.org_name, 120, "Organization name");
            Validate.noControl(v.first_name, "First name");
            Validate.noControl(v.last_name, "Last name");
            Validate.noControl(v.org_name, "Organization name");
            if (raw.email.length > 0) {
                Validate.email(raw.email);
            }
            v.email = orNull(raw.email);
            v.phone = orNull(Validate.phone(raw.phone));
            v.address1 = Validate.required(raw.address1, "Address");
            v.city = Validate.required(raw.city, "City");
            Validate.maxLen(v.address1, 120, "Address");
            Validate.maxLen(v.city, 60, "City");
            Validate.noControl(v.address1, "Address");
            Validate.noControl(v.city, "City");
            v.state = Validate.state(raw.state);
            v.zip = Validate.zip(raw.zip);
            return v;
        }

        /** The person must be at least 18 on today's date (calendar months, so a leap-day birthday is handled by addMonths). */
        private static function checkDob(dob:String):String {
            Validate.required(dob, "Date of birth");
            Validate.date(dob, "Date of birth");
            if (DateUtil.addMonths(dob, MIN_AGE_MONTHS) > DateUtil.today()) {
                throw AppError.validation("An individual customer must be at least 18 years old.");
            }
            return dob;
        }

        private static function duplicatesOf(db:Database, v:Object, excludeId:Number):Array {
            var clauses:Array = [];
            var p:Object = {ex: excludeId};
            var email:String = txt(v.email);
            if (email.length > 0) {
                clauses.push("LOWER(email) = LOWER(:email)");
                p.email = email;
            }
            var zip:String = txt(v.zip);
            if (zip.length > 0) {
                if (txt(v.cust_type) == Const.CUST_BUSINESS && txt(v.org_name).length > 0) {
                    clauses.push("(LOWER(org_name) = LOWER(:org) AND zip = :zip)");
                    p.org = txt(v.org_name);
                    p.zip = zip;
                } else if (txt(v.first_name).length > 0 && txt(v.last_name).length > 0) {
                    clauses.push("(LOWER(first_name) = LOWER(:fn) AND LOWER(last_name) = LOWER(:ln) AND zip = :zip)");
                    p.fn = txt(v.first_name);
                    p.ln = txt(v.last_name);
                    p.zip = zip;
                }
            }
            if (clauses.length == 0) {
                return [];
            }
            return db.query("SELECT * FROM customer WHERE id <> :ex AND (" + clauses.join(" OR ") + ") ORDER BY id", p);
        }
    }
}
