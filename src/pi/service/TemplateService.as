package pi.service {
    import flash.filesystem.File;
    import flash.utils.ByteArray;

    import pi.core.AppError;
    import pi.core.Audit;
    import pi.core.DateUtil;
    import pi.core.Validate;
    import pi.db.Database;
    import pi.security.Context;
    import pi.security.Permission;

    /**
     * Letter templates with {{key}} placeholders. Rendering is a single left-to-right pass: values that are substituted are
     * never scanned again, so a variable value containing "{{x}}" cannot pull in another variable. A token with no value
     * stays visible in the output and is listed in `missing`, so a half-filled letter is obvious instead of silently blank.
     */
    public class TemplateService {
        public static function list(ctx:Context):Array {
            ctx.require(Permission.DOCUMENT_READ);
            return ctx.db.query("SELECT id, code, name, subject, body FROM template ORDER BY code");
        }

        public static function get(ctx:Context, code:String):Object {
            ctx.require(Permission.DOCUMENT_READ);
            return load(ctx.db, code);
        }

        /** Creates or replaces the template with this code (admin). The code is stored upper case. */
        public static function save(ctx:Context, code:String, name:String, subject:String, body:String):void {
            ctx.require(Permission.ADMIN);
            var key:String = normalCode(code);
            var n:String = Validate.required(name, "Name");
            var s:String = Validate.required(subject, "Subject");
            var b:String = Validate.required(body, "Body");
            Validate.maxLen(n, 100, "Name");
            Validate.maxLen(s, 200, "Subject");
            Validate.maxLen(b, 5000, "Body");
            Validate.noControl(n, "Name");
            Validate.noControl(s, "Subject");
            ctx.db.tx(function():void {
                var changed:int = ctx.db.exec("UPDATE template SET name = :n, subject = :s, body = :b WHERE code = :c",
                    {n: n, s: s, b: b, c: key});
                if (changed == 0) {
                    ctx.db.insert("INSERT INTO template (code, name, subject, body) VALUES (:c, :n, :s, :b)", {c: key, n: n, s: s, b: b});
                }
                ctx.audit("template", key, changed == 0 ? "template.create" : "template.update", Audit.OK, n);
            });
        }

        /** Returns {subject, body, missing}. vars is a plain Object of key to value; null values count as missing. */
        public static function render(ctx:Context, code:String, vars:Object):Object {
            ctx.require(Permission.DOCUMENT_READ);
            var t:Object = load(ctx.db, code);
            var missing:Array = [];
            return {subject: fill(String(t.subject), vars, missing), body: fill(String(t.body), vars, missing), missing: missing};
        }

        /**
         * Renders and stores the letter as a txt document of the owner. A letter that still has unfilled tokens is refused,
         * because a letter with raw {{tokens}} must not be filed as if it were final.
         */
        public static function generateLetter(ctx:Context, code:String, ownerType:String, ownerId:Number, vars:Object, dir:File):Number {
            ctx.require(Permission.DOCUMENT_WRITE);
            var r:Object = render(ctx, code, vars);
            var missing:Array = r.missing as Array;
            if (missing.length > 0) {
                throw AppError.validation("The letter needs a value for: " + missing.join(", ") + ".");
            }
            var bytes:ByteArray = new ByteArray();
            bytes.writeUTFBytes("Subject: " + r.subject + "\r\n\r\n" + r.body + "\r\n");
            var fileName:String = normalCode(code).toLowerCase() + "-" + DateUtil.today() + ".txt";
            return DocumentService.storeBytes(ctx, ownerType, ownerId, fileName, bytes, dir, "Generated from template " + normalCode(code));
        }

        /** Inserts the five default templates that are not there yet. Safe to call repeatedly. */
        public static function seedDefaults(db:Database):void {
            var defaults:Array = [
                ["WELCOME", "Welcome letter", "Welcome to your new policy {{policy_no}}",
                    "Dear {{customer_name}},\n\nThank you for choosing us. Your policy {{policy_no}} starts on {{effective_date}}.\n\nSincerely,\n{{sender}}"],
                ["RENEWAL_NOTICE", "Renewal notice", "Your policy {{policy_no}} renews on {{renewal_date}}",
                    "Dear {{customer_name}},\n\nYour policy {{policy_no}} expires on {{renewal_date}}. The renewal premium is {{premium}}.\n\nSincerely,\n{{sender}}"],
                ["CANCELLATION_NOTICE", "Cancellation notice", "Policy {{policy_no}} cancellation",
                    "Dear {{customer_name}},\n\nYour policy {{policy_no}} is cancelled effective {{cancel_date}}. Reason: {{reason}}.\n\nSincerely,\n{{sender}}"],
                ["CLAIM_ACK", "Claim acknowledgement", "We received your claim {{claim_no}}",
                    "Dear {{customer_name}},\n\nWe received your claim {{claim_no}} for the loss on {{loss_date}}. Your adjuster is {{adjuster}}.\n\nSincerely,\n{{sender}}"],
                ["PAYMENT_REMINDER", "Payment reminder", "Invoice {{invoice_no}} is due {{due_date}}",
                    "Dear {{customer_name}},\n\nInvoice {{invoice_no}} for {{amount}} is due on {{due_date}}. Please pay to keep your coverage in force.\n\nSincerely,\n{{sender}}"]
            ];
            db.tx(function():void {
                for (var i:int = 0; i < defaults.length; i++) {
                    var d:Array = defaults[i] as Array;
                    if (int(db.scalar("SELECT COUNT(*) FROM template WHERE code = :c", {c: d[0]})) == 0) {
                        db.insert("INSERT INTO template (code, name, subject, body) VALUES (:c, :n, :s, :b)", {c: d[0], n: d[1], s: d[2], b: d[3]});
                    }
                }
            });
        }

        // ---------------------------------------------------------------- helpers

        private static function normalCode(code:String):String {
            var c:String = Validate.required(code, "Code").toUpperCase();
            if (!/^[A-Z0-9_]{2,40}$/.test(c)) {
                throw AppError.validation("Code may use letters, digits and underscore only (2 to 40 characters).");
            }
            return c;
        }

        private static function load(db:Database, code:String):Object {
            var row:Object = db.one("SELECT id, code, name, subject, body FROM template WHERE code = :c", {c: normalCode(code)});
            if (row == null) {
                throw AppError.notFound("Template");
            }
            return row;
        }

        private static function fill(text:String, vars:Object, missing:Array):String {
            // a fresh RegExp per call: a shared global RegExp keeps lastIndex state between calls
            return text.replace(new RegExp("\\{\\{\\s*([A-Za-z0-9_.]+)\\s*\\}\\}", "g"), function(whole:String, key:String, index:int, source:String):String {
                if (vars != null && vars.hasOwnProperty(key) && vars[key] != null) {
                    return String(vars[key]);
                }
                if (missing.indexOf(key) < 0) {
                    missing.push(key);
                }
                return whole;
            });
        }
    }
}
