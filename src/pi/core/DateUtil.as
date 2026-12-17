package pi.core {
    /**
     * Dates are ISO text "yyyy-MM-dd"; timestamps are "yyyy-MM-dd HH:mm:ss" in UTC. Text compares correctly with < and >.
     * All arithmetic uses UTC so results do not depend on the workstation time zone.
     */
    public class DateUtil {
        private static function pad(n:Number, width:int = 2):String {
            var s:String = String(Math.floor(n));
            while (s.length < width) {
                s = "0" + s;
            }
            return s;
        }

        public static function format(d:Date):String {
            return pad(d.getUTCFullYear(), 4) + "-" + pad(d.getUTCMonth() + 1) + "-" + pad(d.getUTCDate());
        }

        public static function formatStamp(d:Date):String {
            return format(d) + " " + pad(d.getUTCHours()) + ":" + pad(d.getUTCMinutes()) + ":" + pad(d.getUTCSeconds());
        }

        public static function today():String {
            return format(Clock.now());
        }

        public static function stamp():String {
            return formatStamp(Clock.now());
        }

        /** Strict parse of "yyyy-MM-dd" to a UTC midnight Date. Returns null when malformed or not a real calendar date. */
        public static function parse(iso:String):Date {
            if (iso == null || !/^\d{4}-\d{2}-\d{2}$/.test(iso)) {
                return null;
            }
            var y:int = int(iso.substr(0, 4));
            var m:int = int(iso.substr(5, 2));
            var day:int = int(iso.substr(8, 2));
            var d:Date = new Date(Date.UTC(y, m - 1, day));
            if (d.getUTCFullYear() != y || d.getUTCMonth() != m - 1 || d.getUTCDate() != day) {
                return null;
            }
            return d;
        }

        /** Parses "yyyy-MM-dd HH:mm:ss" (or a bare date) to a UTC Date; null when invalid. */
        public static function parseStamp(s:String):Date {
            if (s == null) {
                return null;
            }
            if (s.length == 10) {
                return parse(s);
            }
            if (!/^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$/.test(s)) {
                return null;
            }
            var base:Date = parse(s.substr(0, 10));
            if (base == null) {
                return null;
            }
            var hh:int = int(s.substr(11, 2));
            var mm:int = int(s.substr(14, 2));
            var ss:int = int(s.substr(17, 2));
            if (hh > 23 || mm > 59 || ss > 59) {
                return null;
            }
            return new Date(base.time + ((hh * 60 + mm) * 60 + ss) * 1000);
        }

        public static function isValid(iso:String):Boolean {
            return parse(iso) != null;
        }

        public static function addDays(iso:String, days:int):String {
            var d:Date = parse(iso);
            if (d == null) {
                throw AppError.validation("Invalid date: " + iso);
            }
            return format(new Date(d.time + days * 86400000));
        }

        /** Adds calendar months, clamping the day to the end of a shorter month (Jan 31 + 1 month = Feb 28/29). */
        public static function addMonths(iso:String, months:int):String {
            var d:Date = parse(iso);
            if (d == null) {
                throw AppError.validation("Invalid date: " + iso);
            }
            var total:int = d.getUTCFullYear() * 12 + d.getUTCMonth() + months;
            var y:int = Math.floor(total / 12);
            var m:int = total - y * 12;
            var day:int = d.getUTCDate();
            var last:int = new Date(Date.UTC(y, m + 1, 0)).getUTCDate();
            if (day > last) {
                day = last;
            }
            return format(new Date(Date.UTC(y, m, day)));
        }

        /** Whole days from a to b (b - a). Negative when b is earlier. */
        public static function daysBetween(a:String, b:String):int {
            var da:Date = parse(a);
            var db:Date = parse(b);
            if (da == null || db == null) {
                throw AppError.validation("Invalid date range: " + a + " to " + b);
            }
            return Math.round((db.time - da.time) / 86400000);
        }

        public static function addMinutes(stampText:String, minutes:int):String {
            var d:Date = parseStamp(stampText);
            if (d == null) {
                throw AppError.validation("Invalid timestamp: " + stampText);
            }
            return formatStamp(new Date(d.time + minutes * 60000));
        }

        /** Minutes from a to b (b - a), both timestamps. */
        public static function minutesBetween(a:String, b:String):Number {
            var da:Date = parseStamp(a);
            var db:Date = parseStamp(b);
            if (da == null || db == null) {
                throw AppError.validation("Invalid timestamps.");
            }
            return (db.time - da.time) / 60000;
        }

        public static function isLeap(year:int):Boolean {
            return (year % 4 == 0 && year % 100 != 0) || year % 400 == 0;
        }
    }
}
