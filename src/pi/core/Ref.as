package pi.core {
    import pi.db.Database;

    /** Business reference numbers (CUS-000001, POL-000001, ...) drawn from the counter table. Call inside the creating transaction. */
    public class Ref {
        public static const CUSTOMER:String = "CUS";
        public static const POLICY:String = "POL";
        public static const CLAIM:String = "CLM";
        public static const INVOICE:String = "INV";

        /** Next number for a counter name. The UPDATE and the read happen in the caller's transaction, so a rollback gives the number back. */
        public static function nextNumber(db:Database, name:String):Number {
            var changed:int = db.exec("UPDATE counter SET value = value + 1 WHERE name = :n", {n: name});
            if (changed == 0) {
                db.exec("INSERT INTO counter (name, value) VALUES (:n, 1)", {n: name});
            }
            return Number(db.scalar("SELECT value FROM counter WHERE name = :n", {n: name}));
        }

        public static function format(prefix:String, n:Number):String {
            var s:String = String(n);
            while (s.length < 6) {
                s = "0" + s;
            }
            return prefix + "-" + s;
        }

        /** Convenience: the next formatted reference for a prefix (the prefix doubles as the counter name). */
        public static function next(db:Database, prefix:String):String {
            return format(prefix, nextNumber(db, prefix));
        }
    }
}
