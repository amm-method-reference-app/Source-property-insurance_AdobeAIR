package pi.core {
    import pi.db.Database;

    /** Settings stored in app_config. A missing row falls back to the default below. Money settings are in cents. */
    public class Config {
        public static const SEARCH_LIMIT:String = "SEARCH_LIMIT";
        public static const REFERRAL_TIV_CENTS:String = "REFERRAL_TIV_CENTS";
        public static const REFERRAL_RISK:String = "REFERRAL_RISK";
        public static const CLAIM_PAY_APPROVAL_CENTS:String = "CLAIM_PAY_APPROVAL_CENTS";
        public static const REFUND_APPROVAL_CENTS:String = "REFUND_APPROVAL_CENTS";
        public static const FRAUD_THRESHOLD:String = "FRAUD_THRESHOLD";
        public static const RENEWAL_LEAD_DAYS:String = "RENEWAL_LEAD_DAYS";
        public static const STALE_RESERVE_DAYS:String = "STALE_RESERVE_DAYS";
        public static const REINSTATE_WINDOW_DAYS:String = "REINSTATE_WINDOW_DAYS";
        public static const MAX_INSTALLMENTS:String = "MAX_INSTALLMENTS";
        public static const MAX_DOC_KB:String = "MAX_DOC_KB";
        public static const COMMISSION_RATE_BP:String = "COMMISSION_RATE_BP";
        public static const SESSION_IDLE_MINUTES:String = "SESSION_IDLE_MINUTES";
        public static const LOCKOUT_THRESHOLD:String = "LOCKOUT_THRESHOLD";
        public static const LOCKOUT_MINUTES:String = "LOCKOUT_MINUTES";
        public static const PW_MIN_LENGTH:String = "PW_MIN_LENGTH";
        public static const PW_ITERATIONS:String = "PW_ITERATIONS";
        public static const JOB_INTERVAL_MINUTES:String = "JOB_INTERVAL_MINUTES";
        public static const DEMO_MARKER_KEY:String = "DEMO_MARKER";

        /** key -> default text. */
        public static function defaults():Object {
            return {
                SEARCH_LIMIT: "200",
                REFERRAL_TIV_CENTS: "100000000",
                REFERRAL_RISK: "70",
                CLAIM_PAY_APPROVAL_CENTS: "1000000",
                REFUND_APPROVAL_CENTS: "100000",
                FRAUD_THRESHOLD: "60",
                RENEWAL_LEAD_DAYS: "60",
                STALE_RESERVE_DAYS: "90",
                REINSTATE_WINDOW_DAYS: "30",
                MAX_INSTALLMENTS: "12",
                MAX_DOC_KB: "512",
                COMMISSION_RATE_BP: "1200",
                SESSION_IDLE_MINUTES: "20",
                LOCKOUT_THRESHOLD: "5",
                LOCKOUT_MINUTES: "15",
                PW_MIN_LENGTH: "10",
                PW_ITERATIONS: "1000",
                JOB_INTERVAL_MINUTES: "1440"
            };
        }

        public static function get(db:Database, key:String):String {
            var v:* = db.scalar("SELECT value FROM app_config WHERE key = :k", {k: key});
            if (v != null) {
                return String(v);
            }
            var d:Object = defaults();
            return d.hasOwnProperty(key) ? String(d[key]) : null;
        }

        public static function getInt(db:Database, key:String):int {
            var s:String = get(db, key);
            var n:Number = Number(s);
            if (s == null || isNaN(n) || Math.floor(n) != n) {
                throw new AppError("Configuration value " + key + " is missing or not a whole number.", AppError.VALIDATION);
            }
            return int(n);
        }

        /** For cents values, which can exceed int range. */
        public static function getNumber(db:Database, key:String):Number {
            var s:String = get(db, key);
            var n:Number = Number(s);
            if (s == null || isNaN(n) || !isFinite(n)) {
                throw new AppError("Configuration value " + key + " is missing or not a number.", AppError.VALIDATION);
            }
            return n;
        }

        /** Writes one setting. Caller (AdminService) is responsible for authorization and audit. Unknown keys are refused. */
        public static function set(db:Database, key:String, value:String):void {
            var d:Object = defaults();
            if (!d.hasOwnProperty(key) && key != DEMO_MARKER_KEY) {
                throw AppError.validation("Unknown setting: " + key);
            }
            if (key != DEMO_MARKER_KEY && isNaN(Number(value))) {
                throw AppError.validation("Setting " + key + " must be a number.");
            }
            db.exec("INSERT OR REPLACE INTO app_config (key, value, updated_at) VALUES (:k, :v, :t)",
                {k: key, v: value, t: DateUtil.stamp()});
        }

        /** Row limit for searches, clamped to 1..1000. */
        public static function searchLimit(db:Database):int {
            var n:int = getInt(db, SEARCH_LIMIT);
            return n < 1 ? 1 : (n > 1000 ? 1000 : n);
        }

        /** Clamps a caller-supplied limit to the configured search limit. */
        public static function boundedLimit(db:Database, requested:int):int {
            var max:int = searchLimit(db);
            return (requested < 1 || requested > max) ? max : requested;
        }
    }
}
