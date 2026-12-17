package pi.core {
    /** Input rules shared by every service. Each function throws AppError(VALIDATION) with a user-safe message. */
    public class Validate {
        public static const STATES:Array = [
            "AL", "AK", "AZ", "AR", "CA", "CO", "CT", "DE", "DC", "FL", "GA", "HI", "ID", "IL", "IN", "IA", "KS", "KY", "LA",
            "ME", "MD", "MA", "MI", "MN", "MS", "MO", "MT", "NE", "NV", "NH", "NJ", "NM", "NY", "NC", "ND", "OH", "OK", "OR",
            "PA", "RI", "SC", "SD", "TN", "TX", "UT", "VT", "VA", "WA", "WV", "WI", "WY"
        ];

        public static function trim(s:String):String {
            return s == null ? "" : s.replace(/^\s+|\s+$/g, "");
        }

        public static function required(value:*, label:String):String {
            var s:String = value == null ? "" : trim(String(value));
            if (s.length == 0) {
                throw AppError.validation(label + " is required.");
            }
            return s;
        }

        public static function maxLen(value:String, max:int, label:String):void {
            if (value != null && value.length > max) {
                throw AppError.validation(label + " must be at most " + max + " characters.");
            }
        }

        /** Rejects control characters (keeps tab/newline out of single-line fields). */
        public static function noControl(value:String, label:String):void {
            if (value != null && /[\x00-\x1F\x7F]/.test(value)) {
                throw AppError.validation(label + " contains characters that are not allowed.");
            }
        }

        public static function isEmail(s:String):Boolean {
            return s != null && s.length <= 254 && /^[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(\.[A-Za-z0-9\-]+)*\.[A-Za-z]{2,}$/.test(s);
        }

        public static function email(value:String, label:String = "Email"):void {
            if (!isEmail(value)) {
                throw AppError.validation(label + " is not a valid email address.");
            }
        }

        public static function state(value:String):String {
            var s:String = trim(value).toUpperCase();
            if (STATES.indexOf(s) < 0) {
                throw AppError.validation("State must be a two-letter US state code.");
            }
            return s;
        }

        public static function zip(value:String):String {
            var s:String = trim(value);
            if (!/^\d{5}(-\d{4})?$/.test(s)) {
                throw AppError.validation("ZIP must be 5 digits or ZIP+4.");
            }
            return s;
        }

        public static function phone(value:String):String {
            var s:String = trim(value);
            if (s.length == 0) {
                return s;
            }
            var digits:String = s.replace(/\D/g, "");
            if (digits.length < 10 || digits.length > 15 || !/^[0-9+()\-. ]+$/.test(s)) {
                throw AppError.validation("Phone number is not valid.");
            }
            return s;
        }

        public static function oneOf(value:String, allowed:Array, label:String):String {
            if (allowed.indexOf(value) < 0) {
                throw AppError.validation(label + " must be one of: " + allowed.join(", ") + ".");
            }
            return value;
        }

        public static function intRange(value:*, min:Number, max:Number, label:String):int {
            var n:Number = Number(value);
            if (isNaN(n) || Math.floor(n) != n || n < min || n > max) {
                throw AppError.validation(label + " must be a whole number from " + min + " to " + max + ".");
            }
            return int(n);
        }

        /** A cents amount that must be a whole number and positive (> 0). */
        public static function positiveCents(value:Number, label:String):Number {
            if (!Money.isCents(value) || value <= 0) {
                throw AppError.validation(label + " must be greater than zero.");
            }
            return value;
        }

        public static function nonNegativeCents(value:Number, label:String):Number {
            if (!Money.isCents(value) || value < 0) {
                throw AppError.validation(label + " cannot be negative.");
            }
            return value;
        }

        public static function date(value:String, label:String):String {
            if (!DateUtil.isValid(value)) {
                throw AppError.validation(label + " must be a valid date (yyyy-MM-dd).");
            }
            return value;
        }

        public static function id(value:*, label:String):Number {
            var n:Number = Number(value);
            if (isNaN(n) || Math.floor(n) != n || n < 1) {
                throw AppError.validation(label + " is not a valid id.");
            }
            return n;
        }
    }
}
